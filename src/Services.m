#import "Native.h"
#import <ImageIO/ImageIO.h>
#import <AudioToolbox/AudioHardwareService.h>
#import <IOKit/ps/IOPowerSources.h>
#import <IOKit/ps/IOPSKeys.h>
#import <CoreAudio/CoreAudio.h>
#import <mach/mach.h>
#import <dlfcn.h>
#import <fcntl.h>

extern uint64_t an_remaining(uint64_t, uint64_t);
extern uint64_t an_battery_event(uint64_t, uint64_t, uint64_t);
extern uint64_t an_clip_allowed(uint64_t, uint64_t, uint64_t);
static NSInteger lastChange;
static NSTimer *clipTimer;
static dispatch_source_t fileWatcher;
static NSString *Downloads(void) {
    if (A.demo && A.testPath)
        return A.testPath;
    return [NSHomeDirectory() stringByAppendingPathComponent:@"Downloads"];
}
static int FileIndex(NSArray *files, NSString *path) {
    for (NSUInteger i = 0; i < files.count; i++)
        if ([files[i][@"path"] isEqual:path])
            return i;
    return -1;
}
static void SaveFiles(NSArray *files) {
    A.data[@"files"] = [files copy];
    // Only file references persist. Dragged text and URLs stay in this session.
    NSMutableArray *references = [NSMutableArray array];
    for (NSDictionary *item in files)
        if (item[@"path"])
            [references addObject:item];
    [A.prefs setObject:references forKey:@"files"];
    [A refresh];
}
static void CommitDrop(NSArray *files) {
    BOOL changed = files.count != [A.data[@"files"] count];
    SaveFiles(files);
    if (changed && On(@"fileAlerts"))
        [A notice:3
              head:@"File Tray"
              body:Format(@"%lu item%@ in Tray", files.count, files.count == 1 ? @"" : @"s")
            symbol:@"tray.fill"
              page:@"tray"
             agent:@""];
}
void AddFiles(NSArray<NSURL *> *urls) {
    NSMutableArray *files = [A.data[@"files"] mutableCopy];
    for (NSURL *u in urls) {
        if (!u.isFileURL || !u.path.length || FileIndex(files, u.path) >= 0)
            continue;
        [files addObject:@{@"name" : u.lastPathComponent, @"path" : u.path}];
    }
    CommitDrop(files);
}
static NSArray *ClipTypes(void) {
    return @[ @"All", @"Text", @"Links", @"Images", @"Files", @"Colors" ];
}
static void PrepareClips(ANPane *p, NSString *query) {
    NSMutableArray *matches = [NSMutableArray array];
    NSString *kind = p.state[@"clipType"] ?: @"All";
    for (NSDictionary *c in A.clips)
        if (([kind isEqual:@"All"] || [c[@"kind"] isEqual:kind]) &&
            (!query.length || [c[@"text"] localizedCaseInsensitiveContainsString:query] ||
             [c[@"detail"] localizedCaseInsensitiveContainsString:query]))
            [matches addObject:c];
    const NSUInteger size = 4, pages = (matches.count + size - 1) / size;
    NSUInteger page = MIN(pages ?: 1, (NSUInteger)MAX(1, [p.state[@"clipNumber"] integerValue]));
    p.state[@"clipPages"] = @(pages);
    p.state[@"clipNumber"] = @(page);
    NSUInteger start = (page - 1) * size;
    p.state[@"clips"] = [matches subarrayWithRange:NSMakeRange(start, MIN(size, matches.count - start))];
}
// Retain only the specific payload we support. Never read a file's contents.
static NSMutableDictionary *ReadClip(NSPasteboard *board) {
    NSMutableDictionary *item = [NSMutableDictionary dictionary];
    if ([board availableTypeFromArray:@[ NSPasteboardTypeFileURL ]]) {
        NSArray<NSURL *> *urls = [board readObjectsForClasses:@[ NSURL.class ]
                                                      options:@{
                                                          NSPasteboardURLReadingFileURLsOnlyKey : @YES
                                                      }];
        if (!urls.count || urls.count > 128)
            return nil;
        item[@"files"] = urls;
        item[@"kind"] = @"Files";
        item[@"text"] = urls.count == 1 ? urls.firstObject.lastPathComponent : Format(@"%lu files", urls.count);
        item[@"detail"] = [[urls valueForKey:@"path"] componentsJoinedByString:@" · "];
        return item;
    }
    NSString *imageType = [board availableTypeFromArray:@[ NSPasteboardTypePNG, NSPasteboardTypeTIFF ]];
    if (imageType) {
        NSData *data = [board dataForType:imageType];
        if (!data.length || data.length > 8 * 1024 * 1024)
            return nil;
        CGImageSourceRef source = CGImageSourceCreateWithData((__bridge CFDataRef)data, NULL);
        if (!source)
            return nil;
        NSDictionary *meta = CFBridgingRelease(CGImageSourceCopyPropertiesAtIndex(source, 0, NULL));
        NSUInteger w = [meta[(id)kCGImagePropertyPixelWidth] unsignedIntegerValue];
        NSUInteger h = [meta[(id)kCGImagePropertyPixelHeight] unsignedIntegerValue];
        CGImageRef thumb = w && h && w <= 16384 && h <= 16384 && w * h <= 32000000
                               ? CGImageSourceCreateThumbnailAtIndex(
                                     source, 0, (__bridge CFDictionaryRef) @{
                                         (id)kCGImageSourceCreateThumbnailFromImageAlways : @YES,
                                         (id)kCGImageSourceThumbnailMaxPixelSize : @64
                                     })
                               : NULL;
        CFRelease(source);
        if (!thumb)
            return nil;
        item[@"thumbnail"] = [[NSImage alloc] initWithCGImage:thumb size:NSZeroSize];
        CGImageRelease(thumb);
        item[@"image"] = data;
        item[@"format"] = imageType;
        item[@"text"] = Format(@"Image · %lu × %lu", w, h);
        item[@"kind"] = @"Images";
        return item;
    }
    NSColor *color =
        [board availableTypeFromArray:@[ NSPasteboardTypeColor ]]
            ? [[NSColor colorFromPasteboard:board] colorUsingColorSpace:NSColorSpace.sRGBColorSpace]
            : nil;
    NSString *text = [board stringForType:NSPasteboardTypeString] ?: [board stringForType:NSPasteboardTypeURL];
    if (color) {
        text = Format(@"#%02X%02X%02X", (int)round(color.redComponent * 255),
                      (int)round(color.greenComponent * 255), (int)round(color.blueComponent * 255));
        item[@"nativeColor"] = @YES;
    }
    if (!an_clip_allowed(A.locked, text.length, 0))
        return nil;
    NSString *trim = [text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (!trim.length)
        return nil;
    if ([trim rangeOfString:@"^#(?:[a-fA-F0-9]{3}|[a-fA-F0-9]{6}|[a-fA-F0-9]{8})$"
                    options:NSRegularExpressionSearch]
                .location != NSNotFound &&
        !color) {
        NSString *hex = [trim substringFromIndex:1];
        if (hex.length == 3)
            hex = Format(@"%C%C%C%C%C%C", [hex characterAtIndex:0], [hex characterAtIndex:0],
                         [hex characterAtIndex:1], [hex characterAtIndex:1], [hex characterAtIndex:2],
                         [hex characterAtIndex:2]);
        unsigned n = 0;
        [[NSScanner scannerWithString:[hex substringToIndex:6]] scanHexInt:&n];
        color = [NSColor colorWithSRGBRed:(n >> 16) / 255.
                                    green:((n >> 8) & 255) / 255.
                                     blue:(n & 255) / 255.
                                    alpha:1];
    }
    if (color)
        item[@"swatch"] = color;
    NSURL *url = [NSURL URLWithString:trim];
    BOOL link =
        url.host.length && [@[ @"http", @"https" ] containsObject:url.scheme.lowercaseString] &&
        [trim rangeOfCharacterFromSet:NSCharacterSet.whitespaceAndNewlineCharacterSet].location == NSNotFound;
    item[@"kind"] = color ? @"Colors" : link ? @"Links" : @"Text";
    item[@"text"] = text;
    if (link && [board availableTypeFromArray:@[ NSPasteboardTypeURL ]])
        item[@"url"] = url;
    return item;
}
BOOL WriteClip(NSDictionary *entry, NSPasteboard *board) {
    [board clearContents];
    if (entry[@"files"])
        return [board writeObjects:entry[@"files"]];
    if (entry[@"image"])
        return [board setData:entry[@"image"] forType:entry[@"format"]];
    if (entry[@"nativeColor"])
        [entry[@"swatch"] writeToPasteboard:board];
    if (entry[@"url"])
        [board setString:[entry[@"url"] absoluteString] forType:NSPasteboardTypeURL];
    return [board setString:entry[@"text"] forType:NSPasteboardTypeString];
}
static BOOL PrivateBoard(NSPasteboard *board) {
    NSArray *excluded = @[
        @"org.nspasteboard.ConcealedType", @"org.nspasteboard.TransientType",
        @"org.nspasteboard.AutoGeneratedType", @"com.agilebits.onepassword",
        @"de.petermaurer.TransientPasteboardType", @"com.apple.is-remote-clipboard"
    ];
    return [board availableTypeFromArray:excluded] != nil;
}
BOOL TrayAccepts(NSPasteboard *board) {
    return !A.locked && !PrivateBoard(board) &&
        [board availableTypeFromArray:@[ NSPasteboardTypeFileURL, NSPasteboardTypeURL, NSPasteboardTypeString ]];
}
BOOL TrayDrop(NSPasteboard *board) {
    if (!TrayAccepts(board))
        return NO;
    if ([board availableTypeFromArray:@[ NSPasteboardTypeFileURL ]]) {
        NSArray *files = [board readObjectsForClasses:@[ NSURL.class ]
                                            options:@{NSPasteboardURLReadingFileURLsOnlyKey:@YES}];
        if (files.count)
            AddFiles(files);
        return files.count > 0;
    }
    NSMutableArray *items = [A.data[@"files"] mutableCopy];
    BOOL accepted = NO;
    for (NSPasteboardItem *source in board.pasteboardItems) {
        NSString *text = [source stringForType:NSPasteboardTypeURL] ?: [source stringForType:NSPasteboardTypeString];
        if (!an_clip_allowed(A.locked, text.length, 0))
            continue;
        NSString *trim = [text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        if (!trim.length)
            continue;
        accepted = YES;
        if ([[items valueForKey:@"text"] containsObject:text])
            continue;
        NSURL *url = [NSURL URLWithString:trim];
        BOOL link = url.host.length && [@[ @"https", @"http" ] containsObject:url.scheme.lowercaseString] &&
                    [trim rangeOfCharacterFromSet:NSCharacterSet.whitespaceAndNewlineCharacterSet].location == NSNotFound;
        NSString *name = link ? url.host : [trim componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet].firstObject;
        [items addObject:@{@"text":text, @"name":name, @"link":@(link)}];
    }
    if (items.count != [A.data[@"files"] count])
        CommitDrop(items);
    return accepted;
}
id<NSPasteboardWriting> TrayContent(NSDictionary *item) {
    if (item[@"path"])
        return TrayWriter([NSURL fileURLWithPath:item[@"path"]]);
    NSPasteboardItem *writer = [NSPasteboardItem new];
    [writer setString:item[@"text"] forType:NSPasteboardTypeString];
    if ([item[@"link"] boolValue])
        [writer setString:[item[@"text"] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet]
                  forType:NSPasteboardTypeURL];
    return writer;
}
static void Collect(NSPasteboard *board) {
    if (!On(@"clipboard") || A.locked || lastChange == board.changeCount)
        return;
    lastChange = board.changeCount;
    if (PrivateBoard(board))
        return;
    NSString *app = NSWorkspace.sharedWorkspace.frontmostApplication.bundleIdentifier.lowercaseString;
    if (!A.demo)
        for (NSString *part in
             @[ @"password", @"anypass", @"bitwarden", @"keychain", @"keepass", @"vaultwarden", @"dashlane" ])
            if ([app containsString:part])
                return;
    NSMutableDictionary *item = ReadClip(board);
    if (!item || lastChange != board.changeCount || A.locked)
        return;
    NSString *payload = item[@"files"] ? @"files" : item[@"image"] ? @"image" : @"text";
    NSUInteger bytes = [item[@"image"] length];
    for (NSDictionary *entry in A.clips.copy) {
        if ([entry[payload] isEqual:item[payload]] && [entry[@"kind"] isEqual:item[@"kind"]])
            [A.clips removeObject:entry];
        else
            bytes += [entry[@"image"] length];
    }
    item[@"id"] = NSUUID.UUID.UUIDString;
    [A.clips insertObject:item atIndex:0];
    while (A.clips.count > 50 || bytes > 24 * 1024 * 1024) {
        bytes -= [A.clips.lastObject[@"image"] length];
        [A.clips removeLastObject];
    }
    if (On(@"clipAlerts"))
        [A notice:3
              head:@"Clipboard"
              body:Format(@"%lu clip%@", A.clips.count, A.clips.count == 1 ? @"" : @"s")
            symbol:@"doc.on.clipboard"
              page:@"clips"
             agent:@""];
    for (ANPane *p in A.panes.copy)
        if ([p.state[@"page"] isEqual:@"clips"] && !p.editing)
            [p render];
}
#ifdef BLOTCH_PROBES
void TestClip(NSPasteboard *board) {
    Collect(board);
}
#endif
static void Paste(ANPane *p, NSString *idString) {
    for (NSDictionary *entry in A.clips)
        if ([entry[@"id"] isEqual:idString]) {
            if (A.demo)
                return;
            NSPasteboard *pb = NSPasteboard.generalPasteboard;
            if (!WriteClip(entry, pb)) {
                [p warn:@"Could not copy this item."];
                return;
            }
            lastChange = pb.changeCount;
            NSInteger written = lastChange;
            NSRunningApplication *target = A.previous;
            if (!AXIsProcessTrusted() || !target || target.terminated) {
                [p warn:@"Copied. Press ⌘V to paste."];
                return;
            }
            [p collapse];
            [target activateWithOptions:0];
            Later(.15, ^{
                if (NSWorkspace.sharedWorkspace.frontmostApplication.processIdentifier !=
                        target.processIdentifier ||
                    A.locked || pb.changeCount != written)
                    return;
                for (int i = 0; i < 2; i++) {
                    CGEventRef e = CGEventCreateKeyboardEvent(NULL, 9, i == 0);
                    if (!e)
                        continue;
                    CGEventSetFlags(e, kCGEventFlagMaskCommand);
                    CGEventPostToPid(target.processIdentifier, e);
                    CFRelease(e);
                }
            });
            return;
        }
}

static NSInteger scanNumber;
static void Scan(void) {
    NSInteger seq = ++scanNumber;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        NSFileManager *fm = NSFileManager.defaultManager;
        NSError *error = nil;
        NSArray *all = [fm contentsOfDirectoryAtPath:Downloads() error:&error];
        NSMutableArray *list = [NSMutableArray array];
        for (NSString *file in all) {
            if (![@[ @"crdownload", @"download", @"part", @"opdownload" ]
                    containsObject:file.pathExtension.lowercaseString])
                continue;
            NSString *path = [Downloads() stringByAppendingPathComponent:file];
            NSNumber *bytes = [fm attributesOfItemAtPath:path error:nil][NSFileSize];
            [list addObject:@{
                @"name" : file,
                @"size" : bytes.longLongValue > 4096
                    ? [NSByteCountFormatter stringFromByteCount:bytes.longLongValue
                                                     countStyle:NSByteCountFormatterCountStyleFile]
                    : @"Downloading…"
            }];
        }
        Later(0, ^{
            if (seq != scanNumber || !On(@"downloads"))
                return;
            A.data[@"downloadsReadable"] = @(!error);
            NSArray *old = A.data[@"downloads"];
            A.data[@"downloads"] = list;
            A.data[@"downloadNote"] = error ? @"Allow Downloads access in System Settings." : @"";
            if ([old isEqual:list])
                return;
            for (NSDictionary *d in old) {
                NSString *final = [d[@"name"] stringByDeletingPathExtension];
                if (![all containsObject:d[@"name"]] && [all containsObject:final])
                    [A notice:4
                          head:@"Downloaded"
                          body:final
                        symbol:@"checkmark.circle.fill"
                          page:@"downloads"
                         agent:@""];
            }
            if (list.count > old.count)
                [A notice:5
                      head:@"Downloading"
                      body:list.firstObject[@"name"]
                    symbol:@"arrow.down.circle"
                      page:@"downloads"
                     agent:@""];
            for (ANPane *p in A.panes.copy)
                if ([p.state[@"page"] isEqual:@"downloads"])
                    [p render];
        });
    });
}

static void WatchDownloads(void) {
    if (fileWatcher) {
        dispatch_source_cancel(fileWatcher);
        fileWatcher = nil;
    }
    NSInteger seq = ++scanNumber;
    A.data[@"downloads"] = @[];
    if (!On(@"downloads"))
        return;
    NSString *path = Downloads();
    // Opening Downloads may wait for a macOS access prompt after an update.
    // Keep the media stream and the first frame independent of that prompt.
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        int fd = open(path.fileSystemRepresentation, O_EVTONLY | O_CLOEXEC);
        Later(0, ^{
            if (seq != scanNumber || !On(@"downloads")) {
                if (fd >= 0)
                    close(fd);
                return;
            }
            if (fd >= 0) {
                fileWatcher = dispatch_source_create(DISPATCH_SOURCE_TYPE_VNODE, fd,
                                                     DISPATCH_VNODE_WRITE | DISPATCH_VNODE_RENAME,
                                                     dispatch_get_main_queue());
                dispatch_source_set_event_handler(fileWatcher, ^{
                    if (On(@"downloads"))
                        Scan();
                });
                dispatch_source_set_cancel_handler(fileWatcher, ^{
                    close(fd);
                });
                dispatch_resume(fileWatcher);
            }
            Scan();
        });
    });
}
#ifdef BLOTCH_PROBES
void TestDownloads(void) {
    WatchDownloads();
}
#endif
static void Stats(BOOL visible) {
    mach_msg_type_number_t n = HOST_CPU_LOAD_INFO_COUNT;
    host_cpu_load_info_data_t load = {0};
    static uint32_t before[CPU_STATE_MAX];
    double total = 0, idle = 0;
    mach_port_t host = mach_host_self();
    if (host_statistics(host, HOST_CPU_LOAD_INFO, (host_info_t)&load, &n) == KERN_SUCCESS) {
        for (int i = 0; i < CPU_STATE_MAX; i++) {
            uint32_t diff = load.cpu_ticks[i] - before[i];
            before[i] = load.cpu_ticks[i];
            total += diff;
            if (i == CPU_STATE_IDLE)
                idle = diff;
        }
    }
    A.data[@"cpuUsage"] = @(total ? 100 - 100 * idle / total : 0);
    if (!visible) {
        mach_port_deallocate(mach_task_self(), host);
        return;
    }
    n = HOST_VM_INFO64_COUNT;
    vm_statistics64_data_t vm = {0};
    BOOL memoryOK = host_statistics64(host, HOST_VM_INFO64, (host_info64_t)&vm, &n) == KERN_SUCCESS;
    mach_port_deallocate(mach_task_self(), host);
    double used =
        (vm.active_count + vm.wire_count + vm.compressor_page_count) * (double)vm_page_size / (1ull << 30);
    NSURL *vol = [NSURL fileURLWithPath:NSHomeDirectory()];
    NSDictionary *disk = [vol resourceValuesForKeys:@[NSURLVolumeAvailableCapacityKey, NSURLVolumeTotalCapacityKey]
                                              error:nil];
    NSNumber *free = disk[NSURLVolumeAvailableCapacityKey], *capacity = disk[NSURLVolumeTotalCapacityKey];
    NSProcessInfo *info = NSProcessInfo.processInfo;
    double memory = info.physicalMemory / (double)(1ull << 30);
    // Preserve the last valid sample when two views open within the same CPU tick.
    NSDictionary *cpu = !total ? At(A.data[@"stats"], 0) : nil;
    NSString *diskValue = free ? [NSByteCountFormatter stringFromByteCount:free.longLongValue
                                                               countStyle:NSByteCountFormatterCountStyleFile] : @"—";
    if (free.doubleValue >= 1e9 && free.doubleValue < 1e12)
        diskValue = Format(@"%.1f GB", free.doubleValue / 1e9);
    A.data[@"stats"] = @[
        cpu ?: @{@"name":@"CPU", @"icon":@"cpu", @"fraction":@(total ? 1 - idle / total : -1),
                 @"value":total ? Format(@"%.1f%%", 100 - 100 * idle / total) : @"—"},
        @{@"name":@"RAM estimate", @"icon":@"memorychip",
          @"fraction":@(memoryOK && memory > 0 ? MIN(1, used / memory) : -1),
          @"value":memoryOK ? Format(@"%.1f GB", used) : @"—"},
        @{@"name":@"Disk free", @"icon":@"internaldrive",
          @"fraction":@(free && capacity.doubleValue > 0 ? MIN(1, free.doubleValue / capacity.doubleValue) : -1),
          @"value":diskValue}
    ];
    A.data[@"systemInfo"] =
        Format(@"%lu cores   ·   %.0f GB memory   ·   %@ uptime", info.processorCount,
               info.physicalMemory / (double)(1ull << 30), Format(@"%.1f h", info.systemUptime / 3600));
}
void ShowBattery(int percent, BOOL onPower, BOOL charging) {
    if (percent < 0 || percent > 100)
        return;
    // SF Symbols has five charge levels and a separate charging bolt.
    // Keep the exact percentage for the caption and warning thresholds.
    int fill = 25 * ((percent + 12) / 25);
    BOOL filling = onPower && charging && percent < 100;
    NSString *label = percent == 100 ? @"Battery full"
                      : filling      ? @"Charging"
                      : onPower      ? @"Plugged in"
                                     : @"On battery";
    A.data[@"batteryLevel"] = @(percent);
    [A notice:3
          head:@"Battery"
          body:Format(@"%@  %d%%", label, percent)
        symbol:filling ? @"battery.100.bolt" : Format(@"battery.%d", fill)
          page:@"stats"
         agent:@""];
}
void UpdatePower(int percent, BOOL ac, BOOL charging) {
    if (!On(@"battery") || percent < 0 || percent > 100 || A.locked)
        return;
    NSDictionary *before = A.data[@"powerSample"];
    if (!before ? percent <= 20 && !ac :
        an_battery_event([before[@"level"] intValue], percent, ac != [before[@"ac"] boolValue]) != 0)
        ShowBattery(percent, ac, charging);
    A.data[@"powerSample"] = @{@"level": @(percent), @"ac": @(ac)};
}
static void Battery(void) {
    CFTypeRef info = IOPSCopyPowerSourcesInfo();
    if (!info)
        return;
    NSArray *list = CFBridgingRelease(IOPSCopyPowerSourcesList(info));
    for (id item in list) {
        NSDictionary *d =
            (__bridge NSDictionary *)IOPSGetPowerSourceDescription(info, (__bridge CFTypeRef)item);
        if (![d[@kIOPSTypeKey] isEqual:@kIOPSInternalBatteryType])
            continue;
        NSNumber *capacity = d[@kIOPSCurrentCapacityKey];
        int percent = capacity.intValue;
        if (!capacity || percent < 0 || percent > 100)
            continue;
        BOOL ac = [d[@kIOPSPowerSourceStateKey] isEqual:@kIOPSACPowerValue];
        UpdatePower(percent, ac, [d[@kIOPSIsChargingKey] boolValue]);
    }
    CFRelease(info);
}

static CFRunLoopSourceRef powerSource;
static void PowerChanged(void *context) {
    if (!A.locked && On(@"battery"))
        Battery();
}
static void BindPower(void) {
    if (!On(@"battery")) {
        if (powerSource) {
            CFRunLoopSourceInvalidate(powerSource);
            CFRelease(powerSource);
            powerSource = NULL;
        }
        return;
    }
    if (!powerSource) {
        powerSource = IOPSNotificationCreateRunLoopSource(PowerChanged, NULL);
        if (powerSource)
            CFRunLoopAddSource(CFRunLoopGetMain(), powerSource, kCFRunLoopCommonModes);
    }
    PowerChanged(NULL);
}

static BOOL watchingOutput, pendingOutputName;
static AudioObjectID output;
static AudioObjectPropertyAddress device = {kAudioHardwarePropertyDefaultOutputDevice,
                                            kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain};
static AudioObjectPropertyAddress volume = {kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
                                            kAudioDevicePropertyScopeOutput, kAudioObjectPropertyElementMain};
static AudioObjectPropertyAddress mute = {kAudioDevicePropertyMute, kAudioDevicePropertyScopeOutput,
                                          kAudioObjectPropertyElementMain};
static AudioObjectPropertyListenerBlock deviceListener, volumeListener;
static void Volume(void) {
    Float32 f = 0;
    UInt32 size = sizeof(f), off = 0;
    if (AudioObjectGetPropertyData(output, &volume, 0, NULL, &size, &f) != noErr)
        return;
    AudioObjectGetPropertyData(output, &mute, 0, NULL, &size, &off);
    UpdateVolume(f, off != 0);
}
void UpdateVolume(float f, BOOL off) {
    if (!On(@"hud") || !isfinite(f) || f < 0 || f > 1)
        return;
    [A notice:3
          head:@"Volume"
          body:off ? @"Muted" : Format(@"Volume    %.0f%%", f * 100)
        symbol:off ? @"speaker.slash.fill" : @"speaker.wave.2.fill"
          page:@"stats"
         agent:@""];
}
static void BindAudio(void) {
    if (!volumeListener)
        volumeListener = ^(UInt32 n, const AudioObjectPropertyAddress *addresses) {
            if (On(@"hud"))
                Volume();
        };
    if (!deviceListener)
        deviceListener = ^(UInt32 n, const AudioObjectPropertyAddress *addresses) {
            BindAudio();
        };
    BOOL enabled = On(@"hud") || On(@"headphones");
    if (watchingOutput && !enabled) {
        AudioObjectRemovePropertyListenerBlock(kAudioObjectSystemObject, &device, dispatch_get_main_queue(),
                                               deviceListener);
        watchingOutput = NO;
    }
    if (output) {
        AudioObjectRemovePropertyListenerBlock(output, &volume, dispatch_get_main_queue(), volumeListener);
        AudioObjectRemovePropertyListenerBlock(output, &mute, dispatch_get_main_queue(), volumeListener);
        output = 0;
    }
    if (!enabled)
        return;
    if (!watchingOutput)
        watchingOutput = AudioObjectAddPropertyListenerBlock(kAudioObjectSystemObject, &device,
                                                            dispatch_get_main_queue(), deviceListener) == noErr;
    UInt32 s = sizeof(output);
    if (AudioObjectGetPropertyData(kAudioObjectSystemObject, &device, 0, NULL, &s, &output) != noErr)
        return;
    pendingOutputName = !OutputChanged(output);
    if (!On(@"hud"))
        return;
    AudioObjectAddPropertyListenerBlock(output, &volume, dispatch_get_main_queue(), volumeListener);
    AudioObjectAddPropertyListenerBlock(output, &mute, dispatch_get_main_queue(), volumeListener);
}
static void Brightness(void) {
    static int (*readBrightness)(CGDirectDisplayID, float *);
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        void *library = dlopen("/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices",
                               RTLD_LAZY | RTLD_LOCAL);
        if (library)
            readBrightness = dlsym(library, "DisplayServicesGetBrightness");
    });
    if (!readBrightness)
        return;
    for (NSScreen *s in NSScreen.screens) {
        NSNumber *key = s.deviceDescription[@"NSScreenNumber"];
        float f = 0;
        if (readBrightness(key.unsignedIntValue, &f) == 0)
            UpdateBrightness(key, f);
    }
}
void UpdateBrightness(NSNumber *key, float f) {
    if (!On(@"brightness") || !key || f < 0 || f > 1 || !isfinite(f))
        return;
    NSMutableDictionary *previous = A.data[@"brightnessReadings"];
    if (!previous)
        A.data[@"brightnessReadings"] = previous = [NSMutableDictionary dictionary];
    NSNumber *old = previous[key];
    previous[key] = @(f);
    if (old && fabs(old.floatValue - f) > .01)
        [A notice:3
              head:@"Brightness"
              body:Format(@"Brightness    %.0f%%", 100 * f)
            symbol:@"sun.max.fill"
              page:@"stats"
             agent:@""];
}
void PauseClipboard(BOOL paused) {
    if (!clipTimer)
        return;
    if (!paused)
        lastChange = NSPasteboard.generalPasteboard.changeCount;
    clipTimer.fireDate = paused ? NSDate.distantFuture : [NSDate dateWithTimeIntervalSinceNow:.55];
}
static void BindClipboard(void) {
    [clipTimer invalidate];
    clipTimer = nil;
    if (On(@"clipboard")) {
        lastChange = NSPasteboard.generalPasteboard.changeCount;
        clipTimer = [NSTimer scheduledTimerWithTimeInterval:.55
                                                    repeats:YES
                                                      block:^(NSTimer *t) {
                                                          Collect(NSPasteboard.generalPasteboard);
                                                      }];
        clipTimer.tolerance = .1;
        if (A.locked || A.screensAsleep)
            PauseClipboard(YES);
    } else {
        [A.clips removeAllObjects];
        for (ANPane *p in A.panes) {
            [p.state removeObjectsForKeys:@[ @"clips", @"query", @"clipNumber", @"clipPages" ]];
            [p.fields removeObjectForKey:@"search"];
        }
    }
}
void ConfigureServices(NSString *changed) {
    if (A.demo)
        return;
    if (!changed || [changed isEqual:@"clipboard"])
        BindClipboard();
    if (!changed || [changed isEqual:@"hud"] || [changed isEqual:@"headphones"])
        BindAudio();
    if (!changed || [changed isEqual:@"battery"])
        BindPower();
    if (!changed || [changed isEqual:@"downloads"])
        WatchDownloads();
}
void UpdateClock(void) {
    NSUInteger finish = [A.prefs integerForKey:@"deadline"];
    NSUInteger n = an_remaining(finish, (uint64_t)NSDate.date.timeIntervalSince1970);
    A.data[@"remaining"] = @(n);
    if (finish && n == 0) {
        [A.prefs removeObjectForKey:@"deadline"];
        [A notice:2 head:@"Timer" body:@"Time’s up" symbol:@"timer" page:@"focus" agent:@""];
        if (On(@"clockAlerts") && !A.testing)
            [[NSSound soundNamed:@"Glass"] play];
    }
}
void SampleCPUAlert(double usage) {
    if (!On(@"cpuAlert"))
        return;
    int count = usage >= 90 ? MIN(26, [A.data[@"highCPUCount"] intValue] + 1) : 0;
    A.data[@"highCPUCount"] = @(count);
    if (count == 25)
        [A notice:3 head:@"CPU" body:@"CPU above 90% for 2 min" symbol:@"cpu" page:@"stats" agent:@""];
}
void SampleServices(void) {
    UpdateClock();
    if (A.demo)
        return;
    static int tick;
    tick++;
    // A missing device or failed subscription must not disable the alerts.
    if ((!watchingOutput || !output) && (On(@"hud") || On(@"headphones")))
        BindAudio();
    else if (pendingOutputName)
        pendingOutputName = !OutputChanged(output);
    if (!powerSource && On(@"battery") && tick % 12 == 1)
        Battery();
    if (On(@"brightness"))
        Brightness();
    if (!A.testing || [A.data[@"benchmark"] boolValue])
        SampleActivities(tick);
    if (On(@"downloads") && [A.data[@"downloads"] count] && tick % 4 == 0)
        Scan();
    BOOL alert = On(@"cpuAlert") && tick % 5 == 0;
    BOOL visible = NO;
    for (ANPane *p in A.panes)
        if ([p.state[@"page"] isEqual:@"stats"] && [p.state[@"expanded"] boolValue] && p.window.isVisible) {
            visible = YES;
            break;
        }
    if (visible || alert)
        Stats(visible);
    if (alert)
        SampleCPUAlert([A.data[@"cpuUsage"] doubleValue]);
}
BOOL ServiceAction(ANPane *p, NSString *op, NSString *value) {
    if ([op isEqual:@"clearTray"])
        SaveFiles(@[]);
    else if ([op isEqual:@"remove"]) {
        NSMutableArray *files = [A.data[@"files"] mutableCopy];
        if ((NSUInteger)value.integerValue < files.count)
            [files removeObjectAtIndex:value.integerValue];
        SaveFiles(files);
    } else if ([op isEqual:@"add"]) {
        NSOpenPanel *open = NSOpenPanel.openPanel;
        open.allowsMultipleSelection = YES;
        open.canChooseDirectories = YES;
        p.holding = YES;
        [open beginWithCompletionHandler:^(NSModalResponse result) {
            p.holding = NO;
            if (result == NSModalResponseOK)
                AddFiles(open.URLs);
        }];
    } else if ([op isEqual:@"startClock"]) {
        [A.prefs setInteger:(NSInteger)NSDate.date.timeIntervalSince1970 + value.integerValue
                     forKey:@"deadline"];
        UpdateClock();
        [A refresh];
    } else if ([op isEqual:@"stopClock"]) {
        [A.prefs removeObjectForKey:@"deadline"];
        UpdateClock();
        [A refresh];
    } else if ([op isEqual:@"clipFilter"]) {
        [p menu:ClipTypes()
            selected:^(NSString *option) {
                p.state[@"clipType"] = option;
                p.state[@"clipNumber"] = @1;
                [p render];
            }];
    } else if ([op isEqual:@"clipNext"] || [op isEqual:@"clipPrev"]) {
        p.state[@"clipNumber"] = @([p.state[@"clipNumber"] integerValue] + ([op isEqual:@"clipNext"] ? 1 : -1));
        [p render];
    } else if ([op isEqual:@"clearClips"]) {
        if (!A.clips.count)
            return YES;
        NSAlert *alert = [NSAlert new];
        alert.messageText = @"Clear clipboard history?";
        alert.informativeText =
            @"All items in Blotch will be removed. The current Mac clipboard will stay available.";
        [alert addButtonWithTitle:@"Cancel"];
        [alert addButtonWithTitle:@"Clear History"].hasDestructiveAction = YES;
        p.holding = YES;
        NSModalResponse choice = A.testing ? ([A.data[@"confirmClear"] boolValue] ? NSAlertSecondButtonReturn
                                                                                  : NSAlertFirstButtonReturn)
                                           : [alert runModal];
        p.holding = NO;
        if (choice != NSAlertSecondButtonReturn)
            return YES;
        [A.clips removeAllObjects];
        for (ANPane *other in A.panes.copy)
            if ([other.state[@"page"] isEqual:@"clips"])
                [other render];
        [A refresh];
    } else if ([op isEqual:@"prepareClips"])
        PrepareClips(p, value);
    else if ([op isEqual:@"filter"]) {
        p.state[@"clipNumber"] = @1;
        p.state[@"query"] = value;
        [p refreshSearch:@"search"];
    } else if ([op isEqual:@"paste"])
        Paste(p, value);
    else if ([op isEqual:@"stats"])
        Stats(YES);
    else if ([op isEqual:@"revealDownloads"])
        [NSWorkspace.sharedWorkspace openURL:[NSURL fileURLWithPath:Downloads()]];
    else
        return NO;
    return YES;
}
