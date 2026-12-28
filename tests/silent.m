// Local Now Playing metadata only. This fixture does not render any audio.
#import <MediaPlayer/MediaPlayer.h>
#import <AppKit/AppKit.h>
static void Publish(BOOL playing) {
    MPNowPlayingInfoCenter *c = MPNowPlayingInfoCenter.defaultCenter;
    NSSize size = NSMakeSize(96, 96);
    MPMediaItemArtwork *art = [[MPMediaItemArtwork alloc]
        initWithBoundsSize:size requestHandler:^NSImage *(NSSize requested) {
            return [NSImage imageWithSize:requested flipped:NO drawingHandler:^BOOL(NSRect r) {
                [NSColor.systemRedColor setFill];
                NSRectFill(r);
                return YES;
            }];
        }];
    c.nowPlayingInfo = @{
        MPMediaItemPropertyArtwork : art,
        MPMediaItemPropertyTitle : @"Blotch silent check",
        MPMediaItemPropertyArtist : @"Fixture",
        MPMediaItemPropertyPlaybackDuration : @97,
        MPNowPlayingInfoPropertyElapsedPlaybackTime : @14,
        MPNowPlayingInfoPropertyPlaybackRate : playing ? @1 : @0,
        MPNowPlayingInfoPropertyMediaType : @(MPNowPlayingInfoMediaTypeAudio)
    };
    c.playbackState = playing ? MPNowPlayingPlaybackStatePlaying : MPNowPlayingPlaybackStatePaused;
}
int main(void) {
    @autoreleasepool {
        [NSApplication sharedApplication];
        [NSApp setActivationPolicy:NSApplicationActivationPolicyProhibited];
        MPRemoteCommandCenter *r = MPRemoteCommandCenter.sharedCommandCenter;
        [r.pauseCommand addTargetWithHandler:^MPRemoteCommandHandlerStatus(MPRemoteCommandEvent *e) {
            Publish(NO);
            return MPRemoteCommandHandlerStatusSuccess;
        }];
        [r.playCommand addTargetWithHandler:^MPRemoteCommandHandlerStatus(MPRemoteCommandEvent *e) {
            Publish(YES);
            return MPRemoteCommandHandlerStatusSuccess;
        }];
        [r.togglePlayPauseCommand addTargetWithHandler:^MPRemoteCommandHandlerStatus(MPRemoteCommandEvent *e) {
            Publish(NO);
            return MPRemoteCommandHandlerStatusSuccess;
        }];
        Publish(YES);
        [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:8]];
        MPNowPlayingInfoCenter.defaultCenter.nowPlayingInfo = nil;
    }
}
