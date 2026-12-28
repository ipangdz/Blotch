#pragma once
#import <AppKit/AppKit.h>
#import <QuartzCore/QuartzCore.h>
#import <ApplicationServices/ApplicationServices.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>

extern void an_render(void);
extern void an_settings_form(void);
extern void an_event(void);
extern uint64_t an_priority(uint64_t);
extern uint64_t an_dark_ink(uint64_t, uint64_t);
extern uint64_t an_glass_tint(uint64_t, uint64_t);
extern uint64_t an_panel_source(uint64_t, uint64_t, uint64_t, uint64_t);
// Window-local coordinates can change between drag and mouse-up when the
// window resizes. Keep deltas in one global coordinate system, positive up.
static inline NSPoint DragPoint(NSEvent *event) {
    CGEventRef mouse = event.CGEvent;
    if (!mouse)
        return NSEvent.mouseLocation;
    CGPoint point = CGEventGetLocation(mouse);
    return NSMakePoint(point.x, NSMaxY(NSScreen.screens.firstObject.frame) - point.y);
}
static inline NSString *String(id x) {
    return [x isKindOfClass:NSString.class] ? x : [x isKindOfClass:NSNumber.class] ? [x stringValue] : @"";
}
static inline NSString *UTF(const void *p, size_t n) {
    return n ? ([[NSString alloc] initWithBytes:p length:n encoding:NSUTF8StringEncoding] ?: @"") : @"";
}
static inline id At(NSArray *a, NSUInteger i) {
    return i < a.count ? a[i] : nil;
}
static inline void Later(double delay, void (^block)(void)) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay * NSEC_PER_SEC)), dispatch_get_main_queue(),
                   block);
}
static inline NSString *Format(NSString *f, ...) NS_FORMAT_FUNCTION(1, 2);
static inline NSString *Format(NSString *f, ...) {
    va_list a;
    va_start(a, f);
    NSString *s = [[NSString alloc] initWithFormat:f arguments:a];
    va_end(a);
    return s;
}
#import "Style.h"

@class ANPane, ANPlayerMotion;
extern BOOL SongAction(ANPane *pane, NSString *key);
extern void DragSong(ANPane *pane, NSString *key, NSEvent *event);
extern void StopPlayerMotion(ANPane *pane);
extern BOOL PreparingSong(ANPane *pane);
extern NSView *SongBackdrop(ANPane *pane, NSRect frame);
extern ANPane *DetachedPlayer(void);
extern NSMutableDictionary *PlaybackState(ANPane *pane);
extern NSDictionary *PaneMusic(ANPane *pane);
extern void SeekIn(ANPane *pane, double fraction);
extern void PrepareLyricsFor(ANPane *pane);
extern BOOL HasPaneLyrics(ANPane *pane);

@interface ANApp : NSObject <NSApplicationDelegate, NSMenuDelegate>
@property NSUserDefaults *prefs;
@property NSMutableDictionary *data;
@property NSMutableDictionary *songPlayback;
@property NSMutableArray<ANPane *> *panes;
@property NSRunningApplication *previous;
@property NSStatusItem *item;
@property BOOL demo, testing, locked, roundCorners;
@property NSTimer *serviceTimer;
@property BOOL screensAsleep;
@property NSMutableArray *samples;
@property NSMutableArray *notices;
@property NSImage *art;
@property NSMutableArray *clips;
@property NSString *testPath;
- (ANPane *)make:(NSString *)kind screen:(NSScreen *)screen;
- (void)displays;
- (void)updateMenuBar;
- (void)refresh;
- (void)notice:(int)kind
          head:(NSString *)head
          body:(NSString *)body
        symbol:(NSString *)icon
          page:(NSString *)page
         agent:(NSString *)key;
- (void)advanceNotices;
- (void)screenLock:(NSNotification *)note;
- (void)screenPower:(NSNotification *)note;
- (void)warnAccessory:(NSString *)key name:(NSString *)name level:(NSNumber *)level;
- (void)tick;
@end
@interface ANPane : NSObject <NSWindowDelegate, NSSearchFieldDelegate, NSTextFieldDelegate, NSTextViewDelegate>
@property NSWindow *window;
@property NSScreen *display;
@property NSMutableDictionary *state, *fields;
@property NSMutableArray *indexingSettings;
@property(weak) NSScrollView *matchScroll;
@property NSInteger matchIndex;
@property NSView *canvas, *container, *list;
@property NSScrollView *scroll;
@property NSSize target, start;
@property NSPoint scrollPosition;
@property NSString *lastPage, *lastGroup, *material;
@property BOOL overlay, editing, holding, dirty, presented, preview;
@property NSInteger generation;
@property id idleGlobal, idleLocal;
- (BOOL)pageDelta:(NSPoint)delta phase:(NSEventPhase)phase momentum:(NSEventPhase)momentum time:(double)time;
- (void)trackIdleAt:(NSPoint)point;
@property CADisplayLink *link;
@property ANPlayerMotion *songMotion;
@property double began, lastTime;
@property NSView *glass, *playerView, *musicDocument;
@property CGFloat playerInset;
@property(weak) NSView *waveView;
@property(weak) NSTextField *activityTime;
@property(weak) NSButton *backButton;
@property NSScrollView *noteScroll;
- (void)focusNote;
- (void)rememberPlayerOrigin;
- (void)resizeNote:(NSRect)frame;
@property(weak) NSScrollView *lyricView;
@property NSTextField *activeField;
- (instancetype)initWithKind:(NSString *)kind screen:(NSScreen *)screen;
- (void)render;
- (void)act:(NSString *)key input:(NSString *)input;
- (void)act:(NSString *)key;
- (void)show;
- (void)showAtOrigin:(NSValue *)origin;
- (void)collapse;
- (void)warn:(NSString *)why;
- (ANPane *)popout;
- (void)menu:(NSArray<NSString *> *)items selected:(void (^)(NSString *s))block;
- (void)hover:(BOOL)inside;
- (NSString *)displayKey:(NSString *)key;
- (id)value:(NSString *)name;
- (void)sizeTo:(NSSize)size;
@end
@interface ANReading : NSView
@property(nonatomic, copy) NSDictionary *sample;
@property NSUInteger index;
@end

@interface ANPane (Views)
- (void)appear;
- (void)refreshSearch:(NSString *)key;
- (void)showSettingMatches:(NSArray *)matches;
@end
extern BOOL ShouldWelcome(NSUserDefaults *prefs);
extern ANPane *ShowWelcome(NSScreen *display);
extern void PrepareWelcome(ANPane *p);
extern void ToggleLogin(ANPane *p);
extern void UpdateGlassContrast(ANPane *p);
extern NSView *DemoPanel(ANPane *owner, NSRect frame, NSString *page, NSString *material, BOOL island);
extern void DrawDesktop(NSRect r, BOOL light);
extern void DrawTourSky(NSRect r, NSInteger step, BOOL light);
extern void StartUpdates(void);
extern void PrepareUpdates(ANPane *p);
extern void UpdateAction(ANPane *p, NSString *action);
extern void PreparePreferences(ANPane *pane);
extern BOOL PreferenceAction(ANPane *pane, NSString *op, NSString *value);
extern void SearchPreferences(ANPane *pane, NSString *query);
extern void IndexSetting(ANPane *pane, NSString *style, NSString *key, NSString *label, NSString *icon);
extern void RevealSetting(ANPane *pane, NSUInteger index);
extern BOOL CaptureShortcut(ANPane *pane, NSEvent *event);
extern void RegisterShortcuts(void);
extern void UpdateAgentShortcut(void);
extern void RunShortcut(NSString *key);
extern ANApp *A;
extern ANPane *C;
extern BOOL On(NSString *name);
// Measure the painted bounds, not the larger mouse target. A control and
// its outline must follow the same path at every size.
static inline CGFloat ControlRadius(NSRect bounds, CGFloat soft) {
    CGFloat side = MIN(NSWidth(bounds), NSHeight(bounds));
    // Small icon buttons can be narrower than twice their normal radius.
    // Always leave a straight edge in Soft, even on the remove button.
    return A.roundCorners ? side / 2 : MIN(soft, floor(side / 3));
}
// Containers with multiple lines need space at their corners for content.
static inline CGFloat SurfaceRadius(NSRect bounds, CGFloat soft) {
    return MIN(22, ControlRadius(bounds, soft));
}
extern void BuildRoot(ANPane *p);
extern void UpdateOutline(ANPane *p);
static inline NSURL *TrayWriter(NSURL *file) {
    // NSURL's pasteboard writer requires an absolute URL, even for a local drag.
    return file.absoluteURL;
}
extern NSMenu *PanelMenu(ANPane *pane);
extern NSMenu *ChoiceMenu(ANPane *pane, NSString *choice);
extern void AddFiles(NSArray<NSURL *> *urls);
extern BOOL TrayAccepts(NSPasteboard *board);
extern BOOL TrayDrop(NSPasteboard *board);
extern id<NSPasteboardWriting> TrayContent(NSDictionary *item);
extern void ConfigureServices(NSString *changed);
extern BOOL OutputChanged(uint32_t device);
extern void PauseClipboard(BOOL paused);
extern void UpdateClock(void);
extern void ShowBattery(int percent, BOOL onPower, BOOL charging);
extern void SampleServices(void);
extern BOOL ServiceAction(ANPane *p, NSString *op, NSString *value);
extern void WorkConnect(void);
extern void CancelPendingDecisions(void);
extern BOOL WorkAction(ANPane *p, NSString *op, NSString *data);
extern NSString *MusicService(NSDictionary *item);
extern NSImage *ServiceIcon(NSString *provider);
extern NSImage *MediaIcon(NSDictionary *item);
extern void SystemMediaEvent(NSDictionary *values, BOOL delta);
extern void MusicConnect(void);
extern BOOL MusicAction(ANPane *p, NSString *op, NSString *data);
extern void Seek(double fraction);
extern void MusicProgress(void);
#ifdef BLOTCH_PROBES
extern void PrepareProbe(NSArray<NSString *> *args);
extern void FinishProbePreferences(void);
extern void TestRecording(NSWindow *, NSURL *);
extern void ProbeStart(void);
extern void ProbeFixtures(void);
#endif
extern void StopMedia(void);
extern void BrowserStart(void);
extern void ClearWebPlayers(void);
extern void WebMedia(NSDictionary *item);
extern void BrowserSend(NSString *command);
extern NSArray<NSString *> *BrowserOrigins(NSInteger browser, BOOL both);
extern void InstallBridge(void);

@class AVAudioPlayerNode;
@interface ANLocalPlayer : NSObject
@property(readonly) AVAudioPlayerNode *node;
@property(readonly) BOOL playing;
@property(readonly) NSTimeInterval duration;
@property NSTimeInterval currentTime;
- (instancetype)initWithURL:(NSURL *)url;
- (BOOL)play;
- (void)pause;
- (void)stop;
@end
extern ANLocalPlayer *LocalMeterPlayer(void);
extern BOOL LocalMeterEnabled(void);
extern uint64_t an_wave_step(uint64_t history, uint64_t loss);
extern void SyncWaveform(void);
extern void ResetWaveform(void);
extern void ConfigureWaveform(void);
extern void StopWaveform(void);
extern BOOL WaveReading(uint64_t *bars);
extern NSImage *PixelMark(void);
extern void DrawWaveSample(NSRect frame, NSString *style);
extern BOOL DrawLiveWave(NSRect frame, NSString *style);

extern void StartActivities(void);
extern void SampleActivities(int tick);
extern void ActivitySettingChanged(NSString *key);
extern void UpdateAccessories(NSArray *items);
extern void UpdatePairedDevices(NSDictionary *devices);
extern void UpdateDisplayCount(NSUInteger count);
extern void UpdateNetwork(BOOL connected, BOOL wifi);
extern void UpdateActivityState(NSString *key, BOOL enabled);
extern void UpdateOutputDevice(UInt32 identifier, NSString *name);
extern void UpdatePower(int percent, BOOL pluggedIn, BOOL charging);
extern void UpdateVolume(float fraction, BOOL muted);
extern void UpdateBrightness(NSNumber *screen, float fraction);
extern void SampleCPUAlert(double usage);
extern void WatchApplications(NSString *path);
extern NSArray *AccessoryLevels(void);
extern void ToggleRecording(ANPane *pane);
extern void StopRecording(void);
extern BOOL WriteClip(NSDictionary *, NSPasteboard *);

extern void PrepareLibrary(ANPane *p);
extern BOOL FilterMusicOnEdit(ANPane *p);
extern BOOL LibraryAction(ANPane *p, NSString *op, NSString *data);
extern BOOL AdvanceQueue(void);
extern BOOL PreviousSong(ANPane *);
extern BOOL StartLocalFile(NSString *);
extern void ApplyRadio(NSString *, NSArray *);
extern void AddManual(NSDictionary *, BOOL);
extern BOOL PlayAmong(ANPane *, NSDictionary *, NSArray *, NSString *);
extern void QueueOptionsChanged(void);
extern void StopLocalFile(void);
extern void UpdateLyrics(void);
extern BOOL LyricAction(ANPane *p, NSString *op);
extern void ShowLyricLine(ANPane *p);
extern NSView *LyricDocument(ANPane *p, NSRect frame, NSString *hint);
extern void PlayLocalFile(NSString *path);
extern BOOL ToggleFavorite(NSDictionary *song);
extern BOOL IsFavorite(NSDictionary *song);
extern BOOL ValidVideoID(NSString *videoID);
extern BOOL PlayCatalogSong(ANPane *p, NSDictionary *song);
extern void LoadRowImage(NSView *view, NSString *url);
extern NSString *LargeCoverURL(NSString *url);
extern NSImage *PlayerPicture(NSView *view);
extern NSImage *RowImage(NSString *url);

@class WKUserContentController;
extern NSArray *MusicAdRules(NSString *text);
extern void ApplyMusicFilter(WKUserContentController *controller, void (^ready)(BOOL));
extern void MusicFilterChanged(void);
extern BOOL StartYouTube(ANPane *p, NSDictionary *song);
extern void EndYouTube(void);
extern BOOL OwnsYouTube(ANPane *pane);
extern void LayoutYouTube(ANPane *);
extern void PlayerPaneClosed(ANPane *);
extern void TransferYouTube(ANPane *, ANPane *);
extern BOOL CycleBrowser(BOOL wrap);
extern NSUInteger BrowserCount(void);
extern BOOL VisibleSongSource(void);
extern void ControlYouTube(NSString *action, double seconds);
extern void RevealYouTube(void);
extern void EmbeddedMedia(NSDictionary *song);

// A video preview never owns playback or a second audio session.
extern BOOL RequestBrowserFrame(NSString *mediaID, NSUInteger serial);
extern void AcceptBrowserFrame(NSDictionary *packet);
extern BOOL VideoAction(ANPane *pane, NSString *action);
extern void StopVideo(ANPane *pane);
extern NSView *VideoSurface(ANPane *pane, NSRect frame);
extern void VideoMediaChanged(void);
extern NSString *PlaybackKey(void);
extern BOOL HasLyrics(void);
extern void ApplyLyrics(NSString *key, NSString *text, NSString *empty);
extern NSString *MatchLyrics(NSArray *rows, NSDictionary *song);
