#import "Native.h"
#import <AVFoundation/AVFoundation.h>

// Keep one decode path. The waveform reads the same PCM the node sends
// to the output mixer, before any device-level volume adjustment.
@implementation ANLocalPlayer {
    AVAudioEngine *_engine;
    AVAudioFile *_file;
    AVAudioFramePosition _start;
    NSUInteger _generation;
    BOOL _scheduled;
    NSTimeInterval _position;
}
- (instancetype)initWithURL:(NSURL *)url {
    if (!(self = [super init]))
        return nil;
    _file = [[AVAudioFile alloc] initForReading:url
                                   commonFormat:AVAudioPCMFormatFloat32
                                    interleaved:NO
                                          error:nil];
    if (!_file || _file.length <= 0 || !_file.processingFormat.sampleRate)
        return nil;
    _engine = [AVAudioEngine new];
    _node = [AVAudioPlayerNode new];
    [_engine attachNode:_node];
    [_engine connect:_node to:_engine.mainMixerNode format:_file.processingFormat];
    // Attenuate the generated signal in test mode only, after the tap.
    if (A.testing)
        _engine.mainMixerNode.outputVolume = .001;
    [NSNotificationCenter.defaultCenter addObserver:self
                                           selector:@selector(configurationChanged:)
                                               name:AVAudioEngineConfigurationChangeNotification
                                             object:_engine];
    return self;
}
- (NSTimeInterval)duration {
    return _file.length / _file.processingFormat.sampleRate;
}
- (BOOL)playing {
    return _node.playing;
}
- (NSTimeInterval)currentTime {
    AVAudioTime *render = _node.lastRenderTime;
    AVAudioTime *time = render && _scheduled ? [_node playerTimeForNodeTime:render] : nil;
    if (time.sampleTimeValid && time.sampleRate > 0)
        _position = MIN(self.duration,
                        _start / _file.processingFormat.sampleRate + MAX(0, time.sampleTime) / time.sampleRate);
    return _position;
}
- (void)invalidateSegment {
    _generation++;
    _scheduled = NO;
    [_node stop];
}
- (void)setCurrentTime:(NSTimeInterval)seconds {
    BOOL resume = self.playing;
    [self invalidateSegment];
    _position = MIN(self.duration, MAX(0, seconds));
    if (resume)
        [self play];
}
- (BOOL)play {
    if (!_engine.running && ![_engine startAndReturnError:nil])
        return NO;
    if (!_scheduled) {
        _start = llround(_position * _file.processingFormat.sampleRate);
        if (_start >= _file.length)
            _start = 0;
        _scheduled = YES;
        NSUInteger generation = ++_generation;
        AVAudioFrameCount length = (AVAudioFrameCount)MIN(_file.length - _start, UINT32_MAX);
        __weak ANLocalPlayer *weakSelf = self;
        [_node scheduleSegment:_file
                     startingFrame:_start
                        frameCount:length
                            atTime:nil
            completionCallbackType:AVAudioPlayerNodeCompletionDataPlayedBack
                 completionHandler:^(AVAudioPlayerNodeCompletionCallbackType type) {
                     dispatch_async(dispatch_get_main_queue(), ^{
                         ANLocalPlayer *owner = weakSelf;
                         if (!owner || owner->_generation != generation)
                             return;
                         [owner invalidateSegment];
                         owner->_position = 0;
                         [owner->_engine pause];
                         MusicProgress();
                     });
                 }];
    }
    [_node play];
    return _node.playing;
}
- (void)pause {
    [_node pause];
    _position = self.currentTime;
    [_engine pause];
}
- (void)stop {
    [self invalidateSegment];
    [_engine stop];
    _position = 0;
}
- (void)configurationChanged:(NSNotification *)notification {
    dispatch_async(dispatch_get_main_queue(), ^{
        if (!self->_scheduled)
            return;
        BOOL resume = self.playing;
        [self invalidateSegment];
        ResetWaveform();
        if (resume)
            [self play];
        SyncWaveform();
    });
}
@end
