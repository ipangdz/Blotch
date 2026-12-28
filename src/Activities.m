#import "Native.h"
#import <IOKit/IOKitLib.h>
#import <IOBluetooth/IOBluetooth.h>
#import <Network/Network.h>
#import <SystemConfiguration/SystemConfiguration.h>
#import <CoreAudio/CoreAudio.h>
#import <CoreBluetooth/CoreBluetooth.h>
#import <ScreenCaptureKit/ScreenCaptureKit.h>
#import <libproc.h>
#import <fcntl.h>

static void Alert(NSString *title, NSString *value, NSString *icon) {
    [A notice:3 head:title body:value symbol:icon page:@"stats" agent:@""];
}

static id Property(io_registry_entry_t io, CFStringRef key) {
    return CFBridgingRelease(IORegistryEntryCreateCFProperty(io, key, NULL, 0));
}
// Registry access does not initiate Bluetooth discovery or open a HID device.
NSArray *AccessoryLevels(void) {
    NSMutableDictionary *items = [NSMutableDictionary dictionary];
    for (NSString *cls in @[
             @"AppleDeviceManagementHIDEventService", @"AppleHSBluetoothDevice", @"IOBluetoothHIDDriver",
             @"IOHIDDevice"
         ]) {
        io_iterator_t iterator;
        if (IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching(cls.UTF8String), &iterator))
            continue;
        io_object_t io;
        while ((io = IOIteratorNext(iterator))) {
            @autoreleasepool {
                NSString *transport = String(Property(io, CFSTR("Transport")));
                NSNumber *level = Property(io, CFSTR("BatteryPercent"));
                NSNumber *pid = Property(io, CFSTR("ProductID"));
                NSString *name = String(Property(io, CFSTR("Product")));
                if ([transport hasPrefix:@"Bluetooth"] || ([cls isEqual:@"AppleHSBluetoothDevice"] && level)) {
                    NSString *generic = [pid intValue] == 617   ? @"Mouse"
                                        : [pid intValue] == 615 ? @"Keyboard"
                                                                : @"Bluetooth device";
                    NSString *identifier = String(Property(io, CFSTR("SerialNumber")));
                    if (!identifier.length)
                        identifier = name.length ? name : generic;
                    NSString *key = Format(@"%@/%@", String(pid), identifier);
                    NSDictionary *prev = items[key];
                    if (![level isKindOfClass:NSNumber.class] || level.intValue < 0 || level.intValue > 100)
                        level = nil;
                    if (!prev || (!prev[@"level"] && level)) {
                        NSMutableDictionary *row =
                            [@{@"id" : key, @"name" : name.length ? name : generic, @"type" : generic}
                                mutableCopy];
                        if (level)
                            row[@"level"] = level;
                        items[key] = row;
                    }
                }
            }
            IOObjectRelease(io);
        }
        IOObjectRelease(iterator);
    }
    return items.allValues;
}

// Previous samples live only in this process. Removing an alert or
// changing a setting must not reset the other sensors' baselines.
static NSDictionary *previous, *pairedBefore;
static AudioDeviceID oldOutput;
static NSUInteger displayCount;
static BOOL BroadBluetooth(void) {
    return On(@"paired") && (A.demo ? [A.data[@"pairedAccess"] boolValue]
                                   : CBManager.authorization == CBManagerAuthorizationAllowedAlways);
}
static void ReadAccessories(void);
void ActivitySettingChanged(NSString *key) {
    if ([@[ @"caps", @"mic", @"builds", @"vpn" ] containsObject:key])
        [A.data removeObjectForKey:Format(@"sensor.%@", key)];
    if ([key isEqual:@"headphones"])
        oldOutput = 0;
    if ([key isEqual:@"cpuAlert"])
        [A.data removeObjectForKey:@"highCPUCount"];
    if ([key isEqual:@"battery"])
        [A.data removeObjectForKey:@"powerSample"];
    if ([key isEqual:@"brightness"])
        [A.data removeObjectForKey:@"brightnessReadings"];
    if ([key isEqual:@"paired"])
        pairedBefore = nil;
    if ([key isEqual:@"accessories"]) {
        for (NSDictionary *n in A.notices.copy)
            if (n[@"accessory"])
                [A.notices removeObject:n];
        [A advanceNotices];
        previous = nil;
        if (!A.demo && On(@"accessories"))
            ReadAccessories();
    }
}
// Only the device category and percentage leave the accessory monitor.
static NSDictionary *DeviceReading(NSDictionary *item) {
    NSString *name = String(item[@"name"]).lowercaseString;
    NSString *type = item[@"type"];
    NSString *label = @"Bluetooth", *icon = @"dot.radiowaves.left.and.right";
    if ([type isEqual:@"Keyboard"] || [name containsString:@"keyboard"]) {
        label = @"Keyboard";
        icon = @"keyboard";
    } else if ([type isEqual:@"Mouse"] || [name containsString:@"mouse"]) {
        label = @"Mouse";
        icon = @"computermouse";
    } else if ([name containsString:@"trackpad"]) {
        label = @"Trackpad";
        icon = @"trackpad";
    } else if ([name containsString:@"airpods"]) {
        label = @"AirPods";
        icon = @"airpods";
    } else if ([name containsString:@"headphone"] || [name containsString:@"headset"]) {
        label = @"Headphones";
        icon = @"headphones";
    }
    return @{@"type":label, @"icon":icon, @"level":item[@"level"]};
}
void UpdateAccessories(NSArray *items) {
    if (A.locked)
        return;
    BOOL inputAlerts = On(@"bluetooth") && !BroadBluetooth();
    NSMutableDictionary *next = [NSMutableDictionary dictionary];
    NSMutableArray *levels = [NSMutableArray array];
    for (NSDictionary *item in items) {
        NSString *key = item[@"id"], *name = item[@"name"];
        next[key] = item;
        NSDictionary *old = previous[key];
        NSNumber *level = item[@"level"];
        if (level)
            [levels addObject:DeviceReading(item)];
        BOOL low = level && level.intValue <= 20 &&
                   (!old[@"level"] || [old[@"level"] intValue] > 20 ||
                    ([old[@"level"] intValue] > 10 && level.intValue <= 10));
        if (On(@"accessories") && low)
            [A warnAccessory:key name:name level:level];
        else if (inputAlerts && previous && !old)
            Alert(@"Connected", Format(@"%@ connected", name), @"dot.radiowaves.left.and.right");
    }
    for (NSString *key in previous)
        if (!next[key] && inputAlerts)
            Alert(@"Disconnected", Format(@"%@ disconnected", previous[key][@"name"]),
                  @"dot.radiowaves.left.and.right");
    for (NSDictionary *entry in A.notices.copy) {
        NSString *key = entry[@"accessory"];
        if (!key)
            continue;
        NSNumber *level = next[key][@"level"];
        if (!level || level.intValue > 20) {
            [A.notices removeObject:entry];
            [A advanceNotices];
        }
    }
    previous = next;
    [levels sortUsingDescriptors:@[ [NSSortDescriptor sortDescriptorWithKey:@"type" ascending:YES],
                                     [NSSortDescriptor sortDescriptorWithKey:@"level" ascending:YES] ]];
    if (![A.data[@"deviceLevels"] isEqual:levels]) {
        A.data[@"deviceLevels"] = levels.copy;
        for (ANPane *p in A.panes.copy)
            if ([p.state[@"page"] isEqual:@"stats"] && [p.state[@"expanded"] boolValue])
                [p render];
    }
}
static void ReadAccessories(void) {
    static BOOL scanning;
    if (scanning)
        return;
    scanning = YES;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        NSArray *items = AccessoryLevels();
        Later(0, ^{
            scanning = NO;
            UpdateAccessories(items);
        });
    });
}
void UpdateActivityState(NSString *key, BOOL enabled) {
    if (A.locked || !On(key))
        return;
    NSString *sample = Format(@"sensor.%@", key);
    NSNumber *old = A.data[sample];
    if (old && old.boolValue == enabled)
        return;
    A.data[sample] = @(enabled);
    if (!old)
        return;
    if ([key isEqual:@"mic"])
        Alert(@"Input device", enabled ? @"Mic in use" : @"Mic inactive", enabled ? @"mic.fill" : @"mic.slash.fill");
    else if ([key isEqual:@"caps"])
        Alert(@"Caps Lock", enabled ? @"Caps Lock on" : @"Caps Lock off", enabled ? @"capslock.fill" : @"capslock");
    else if ([key isEqual:@"vpn"])
        Alert(@"VPN", enabled ? @"VPN connected" : @"VPN disconnected", enabled ? @"lock.fill" : @"lock.open.fill");
    else if ([key isEqual:@"builds"])
        Alert(@"Xcode", enabled ? @"Build started" : @"Build ended", @"hammer.fill");
}
void UpdateOutputDevice(UInt32 identifier, NSString *name) {
    if (A.locked || !On(@"headphones") || !identifier)
        return;
    if (oldOutput && oldOutput != identifier && name.length)
        Alert(@"Audio output", name, @"headphones");
    oldOutput = identifier;
}
BOOL OutputChanged(AudioDeviceID device) {
    if (!On(@"headphones") || A.locked || !device || device == oldOutput)
        return YES;
    CFStringRef name = NULL;
    if (oldOutput) {
        AudioObjectPropertyAddress address = {kAudioObjectPropertyName, kAudioObjectPropertyScopeGlobal,
                                              kAudioObjectPropertyElementMain};
        UInt32 size = sizeof(name);
        if (AudioObjectGetPropertyData(device, &address, 0, NULL, &size, &name) || !name)
            return NO;
    }
    UpdateOutputDevice(device, CFBridgingRelease(name));
    return YES;
}
static void SampleMicrophone(void) {
    if (!On(@"mic"))
        return;
    AudioObjectPropertyAddress address = {kAudioHardwarePropertyDefaultInputDevice,
                                          kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain};
    AudioDeviceID input = 0;
    UInt32 size = sizeof(input), active = 0;
    if (AudioObjectGetPropertyData(kAudioObjectSystemObject, &address, 0, NULL, &size, &input) || !input)
        return;
    address.mSelector = kAudioDevicePropertyDeviceIsRunningSomewhere;
    if (!AudioObjectGetPropertyData(input, &address, 0, NULL, &size, &active))
        UpdateActivityState(@"mic", active != 0);
}
static BOOL BuildRunning(void) {
    pid_t pids[4096];
    int n = proc_listpids(PROC_ALL_PIDS, 0, pids, sizeof(pids)) / (int)sizeof(pid_t);
    char name[128];
    for (int i = 0; i < n; i++)
        if (proc_name(pids[i], name, sizeof(name)) > 0 && !strcmp(name, "xcodebuild"))
            return YES;
    return NO;
}
static BOOL ConnectedVPN(void) {
    SCPreferencesRef prefs = SCPreferencesCreate(NULL, CFSTR("Blotch"), NULL);
    if (!prefs)
        return NO;
    NSArray *services = CFBridgingRelease(SCNetworkServiceCopyAll(prefs));
    CFRelease(prefs);
    for (id item in services) {
        SCNetworkServiceRef service = (__bridge SCNetworkServiceRef)item;
        SCNetworkInterfaceRef interface = SCNetworkServiceGetInterface(service);
        if (!interface || !SCNetworkServiceGetEnabled(service))
            continue;
        NSString *type = (__bridge NSString *)SCNetworkInterfaceGetInterfaceType(interface);
        if (![@[ @"VPN", @"IPSec", @"PPP" ] containsObject:type])
            continue;
        SCNetworkConnectionRef connection =
            SCNetworkConnectionCreateWithServiceID(NULL, SCNetworkServiceGetServiceID(service), NULL, NULL);
        if (!connection)
            continue;
        SCNetworkConnectionStatus status = SCNetworkConnectionGetStatus(connection);
        CFRelease(connection);
        if (status == kSCNetworkConnectionConnected)
            return YES;
    }
    return NO;
}

// Broader device notifications are opt-in. No discovery, pairing or connection
// attempts. Bluetooth addresses remain in memory for deduplication only.
static void PairedDevices(void) {
    if (!On(@"paired") || (!A.demo && CBManager.authorization == CBManagerAuthorizationDenied)) {
        pairedBefore = nil;
        return;
    }
    NSMutableDictionary *devices = [NSMutableDictionary dictionary];
    for (IOBluetoothDevice *device in IOBluetoothDevice.pairedDevices) {
        if (!device.isConnected || !device.addressString.length)
            continue;
        devices[device.addressString] = device.name.length ? device.name : @"Bluetooth device";
    }
    UpdatePairedDevices(devices);
}
void UpdatePairedDevices(NSDictionary *devices) {
    if (A.locked || !BroadBluetooth())
        return;
    if (pairedBefore) {
        for (NSString *key in devices)
            if (!pairedBefore[key])
                Alert(@"Bluetooth", Format(@"%@ connected", devices[key]), @"dot.radiowaves.left.and.right");
        for (NSString *key in pairedBefore)
            if (!devices[key])
                Alert(@"Bluetooth", Format(@"%@ disconnected", pairedBefore[key]), @"dot.radiowaves.left.and.right");
    }
    pairedBefore = devices;
}
void SampleActivities(int tick) {
    if (On(@"caps"))
        UpdateActivityState(@"caps", (CGEventSourceFlagsState(kCGEventSourceStateCombinedSessionState) &
                                      kCGEventFlagMaskAlphaShift) != 0);
    SampleMicrophone();
    if (tick % 12 == 1 && ((On(@"bluetooth") && !BroadBluetooth()) || On(@"accessories")))
        ReadAccessories();
    if (tick % 5 == 1) {
        PairedDevices();
        if (On(@"vpn"))
            UpdateActivityState(@"vpn", ConnectedVPN());
        if (On(@"builds"))
            UpdateActivityState(@"builds", BuildRunning());
    }
    if (A.data[@"recordStart"]) {
        int sec = (int)(CACurrentMediaTime() - [A.data[@"recordStart"] doubleValue]);
        A.data[@"recordTime"] = Format(@"REC %d:%02d", sec / 60, sec % 60);
    }
}
static NSSet *Apps(NSString *path) {
    NSArray *names = [NSFileManager.defaultManager contentsOfDirectoryAtPath:path error:nil];
    if (!names)
        return nil;
    NSMutableSet *result = [NSMutableSet set];
    for (NSString *name in names)
        if ([name.pathExtension isEqual:@"app"])
            [result addObject:name];
    return result;
}
void WatchApplications(NSString *path) {
    int fd = open(path.fileSystemRepresentation, O_EVTONLY | O_CLOEXEC);
    if (fd < 0)
        return;
    dispatch_source_t watch = dispatch_source_create(DISPATCH_SOURCE_TYPE_VNODE, fd, DISPATCH_VNODE_WRITE,
                                                     dispatch_get_global_queue(QOS_CLASS_UTILITY, 0));
    __block NSSet *names;
    dispatch_source_set_registration_handler(watch, ^{
        names = Apps(path);
    });
    dispatch_source_set_event_handler(watch, ^{
        NSSet *next = Apps(path);
        if (!next)
            return;
        NSMutableSet *missing = [names mutableCopy];
        [missing minusSet:next];
        names = next;
        for (NSString *file in missing)
            Later(3, ^{
                if (On(@"appRemoval") &&
                    ![NSFileManager.defaultManager fileExistsAtPath:[path stringByAppendingPathComponent:file]])
                    Alert(@"Applications", Format(@"%@ removed", file.stringByDeletingPathExtension),
                          @"trash.fill");
            });
    });
    dispatch_source_set_cancel_handler(watch, ^{
        close(fd);
    });
    A.data[path] = watch;
    dispatch_resume(watch);
}
void UpdateDisplayCount(NSUInteger now) {
    if (On(@"displayAlerts") && displayCount && now != displayCount)
        Alert(@"Displays", now > displayCount ? @"Display connected" : @"Display disconnected", @"display");
    displayCount = now;
}
void UpdateNetwork(BOOL active, BOOL wifi) {
    static int lastPath = -1, lastWiFi = -1;
    if (On(@"network") && lastPath >= 0 && lastPath != active)
        Alert(@"Network", active ? @"Back online" : @"Offline", active ? @"network" : @"wifi.slash");
    else if (On(@"wifi") && lastWiFi >= 0 && lastWiFi != wifi)
        Alert(@"Wi-Fi", wifi ? @"Wi-Fi connected" : @"Wi-Fi inactive", wifi ? @"wifi" : @"wifi.slash");
    lastPath = active;
    lastWiFi = wifi;
}
void StartActivities(void) {
    NSNotificationCenter *workspace = NSWorkspace.sharedWorkspace.notificationCenter;
    for (NSString *event in @[ NSWorkspaceDidMountNotification, NSWorkspaceDidUnmountNotification ]) {
        [workspace
            addObserverForName:event
                        object:nil
                         queue:NSOperationQueue.mainQueue
                    usingBlock:^(NSNotification *n) {
                        NSURL *volume = n.userInfo[NSWorkspaceVolumeURLKey];
                        if (!On(@"drives") || ![volume.path hasPrefix:@"/Volumes/"])
                            return;
                        BOOL mounted = [event isEqual:NSWorkspaceDidMountNotification];
                        Alert(@"External drive",
                              Format(@"%@ %@", volume.lastPathComponent, mounted ? @"mounted" : @"ejected"),
                              @"externaldrive.fill");
                    }];
    }
    if (A.demo)
        return;
    WatchApplications(@"/Applications");
    WatchApplications([NSHomeDirectory() stringByAppendingPathComponent:@"Applications"]);
    displayCount = NSScreen.screens.count;
    [NSNotificationCenter.defaultCenter
        addObserverForName:NSApplicationDidChangeScreenParametersNotification
                    object:nil
                     queue:NSOperationQueue.mainQueue
                usingBlock:^(NSNotification *note) {
                    UpdateDisplayCount(NSScreen.screens.count);
                }];
    static nw_path_monitor_t monitor;
    monitor = nw_path_monitor_create();
    nw_path_monitor_set_queue(monitor, dispatch_get_main_queue());
    nw_path_monitor_set_update_handler(monitor, ^(nw_path_t path) {
        UpdateNetwork(nw_path_get_status(path) == nw_path_status_satisfied,
                      nw_path_uses_interface_type(path, nw_interface_type_wifi));
    });
    nw_path_monitor_start(monitor);
}

@interface BlotchCapture : NSObject <SCRecordingOutputDelegate, SCStreamDelegate>
@property SCStream *stream;
@property SCRecordingOutput *output;
@property BOOL ending;
@end
@implementation BlotchCapture
- (void)finish:(BOOL)success {
    Later(0, ^{
        if (A.data[@"recorder"] != self)
            return;
        [A.data removeObjectsForKeys:@[ @"recorder", @"recordStart", @"recordTime" ]];
        Alert(@"Recording", success ? @"Recording saved" : @"Recording unavailable",
              success ? @"checkmark.circle.fill" : @"exclamationmark.circle");
        [A refresh];
    });
}
- (void)recordingOutputDidStartRecording:(SCRecordingOutput *)output {
    Later(0, ^{
        if (A.data[@"recorder"] != self || self.ending)
            return;
        A.data[@"recordStart"] = @(CACurrentMediaTime());
        A.data[@"recordTime"] = @"REC 0:00";
        [A refresh];
    });
}
- (void)recordingOutputDidFinishRecording:(SCRecordingOutput *)output {
    [self finish:YES];
}
- (void)recordingOutput:(SCRecordingOutput *)output didFailWithError:(NSError *)error {
    [self finish:NO];
}
- (void)stream:(SCStream *)stream didStopWithError:(NSError *)error {
    [self finish:NO];
}
- (void)recordFilter:(SCContentFilter *)filter
               width:(NSUInteger)width
              height:(NSUInteger)height
                  to:(NSURL *)url {
    if (A.data[@"recorder"] != self || self.ending || A.locked)
        return;
    SCStreamConfiguration *cfg = [SCStreamConfiguration new];
    cfg.width = width;
    cfg.height = height;
    cfg.capturesAudio = NO;
    cfg.captureMicrophone = NO;
    self.stream = [[SCStream alloc] initWithFilter:filter configuration:cfg delegate:self];
    SCRecordingOutputConfiguration *out = [SCRecordingOutputConfiguration new];
    out.outputURL = url;
    self.output = [[SCRecordingOutput alloc] initWithConfiguration:out delegate:self];
    if (![self.stream addRecordingOutput:self.output error:nil]) {
        [self finish:NO];
        return;
    }
    [self.stream startCaptureWithCompletionHandler:^(NSError *err) {
        if (err)
            [self finish:NO];
        else if (self.ending)
            [self.stream stopCaptureWithCompletionHandler:nil];
    }];
}
- (void)recordDisplay:(CGDirectDisplayID)screen to:(NSURL *)url {
    [SCShareableContent
        getShareableContentExcludingDesktopWindows:NO
                               onScreenWindowsOnly:YES
                                 completionHandler:^(SCShareableContent *c, NSError *error) {
                                     Later(0, ^{
                                         if (A.data[@"recorder"] != self || self.ending || A.locked)
                                             return;
                                         SCDisplay *target = nil;
                                         for (SCDisplay *d in c.displays)
                                             if (d.displayID == screen)
                                                 target = d;
                                         if (!target || error) {
                                             [self finish:NO];
                                             return;
                                         }
                                         NSMutableArray *skip = [NSMutableArray array];
                                         for (SCRunningApplication *app in c.applications)
                                             if (app.processID == getpid())
                                                 [skip addObject:app];
                                         SCContentFilter *filter =
                                             [[SCContentFilter alloc] initWithDisplay:target
                                                                excludingApplications:skip
                                                                     exceptingWindows:@[]];
                                         [self recordFilter:filter
                                                      width:target.width
                                                     height:target.height
                                                         to:url];
                                     });
                                 }];
}
@end
#ifdef BLOTCH_PROBES
// Probe only our own window. Do not enumerate or fall back to a display.
void TestRecording(NSWindow *window, NSURL *url) {
    if (!A.testing || A.data[@"recorder"] || ![NSApp.windows containsObject:window])
        return;
    CGWindowID identifier = (CGWindowID)window.windowNumber;
    BlotchCapture *capture = [BlotchCapture new];
    A.data[@"recorder"] = capture;
    [SCShareableContent
        getCurrentProcessShareableContentWithCompletionHandler:^(SCShareableContent *content, NSError *error) {
            for (SCWindow *w in content.windows) {
                if (w.windowID != identifier || w.owningApplication.processID != getpid())
                    continue;
                SCContentFilter *filter = [[SCContentFilter alloc] initWithDesktopIndependentWindow:w];
                Later(0, ^{
                    [capture recordFilter:filter width:640 height:360 to:url];
                });
                return;
            }
            [capture finish:NO];
        }];
}
#endif
void StopRecording(void) {
    BlotchCapture *capture = A.data[@"recorder"];
    if (!capture || capture.ending)
        return;
    capture.ending = YES;
    if (!capture.stream) {
        [capture finish:NO];
        return;
    }
    [capture.stream stopCaptureWithCompletionHandler:^(NSError *e) {
        if (e)
            [capture finish:NO];
    }];
}
void ToggleRecording(ANPane *pane) {
    if (A.data[@"recorder"]) {
        StopRecording();
        return;
    }
    if (A.testing || A.locked || !On(@"recording") || A.data[@"choosingOutput"])
        return;
    A.data[@"choosingOutput"] = @YES;
    NSScreen *screen = pane.display ?: NSScreen.mainScreen;
    NSNumber *number = screen.deviceDescription[@"NSScreenNumber"];
    NSSavePanel *save = NSSavePanel.savePanel;
    save.message =
        Format(@"Record %@ without audio. Stop in Blotch’s menu or the island.", screen.localizedName);
    save.prompt = @"Start recording";
    save.nameFieldStringValue = @"Screen Recording.mp4";
    save.allowedContentTypes = @[ UTTypeMPEG4Movie ];
    pane.holding = YES;
    [save beginWithCompletionHandler:^(NSModalResponse result) {
        pane.holding = NO;
        [A.data removeObjectForKey:@"choosingOutput"];
        if (result != NSModalResponseOK || !save.URL || A.locked || !On(@"recording"))
            return;
        if ([NSFileManager.defaultManager fileExistsAtPath:save.URL.path]) {
            Alert(@"Recording", @"Choose a new filename", @"exclamationmark.circle");
            return;
        }
        BlotchCapture *capture = [BlotchCapture new];
        A.data[@"recorder"] = capture;
        [capture recordDisplay:number.unsignedIntValue to:save.URL];
        if (pane.overlay)
            [pane collapse];
    }];
}
