#import "Native.h"
#import <AVFoundation/AVFoundation.h>
#import <Accelerate/Accelerate.h>
#import <CoreAudio/AudioHardwareTapping.h>
#import <CoreAudio/CATapDescription.h>
#import <stdatomic.h>

// The horizontal axis is frequency. Each queued item is one simultaneous
// meter reading, never a slice of the display. Only magnitudes leave the tap.
enum { Bins = 168, Capacity = 12 };
typedef struct {
    float high, low, energy;
} Reading;
typedef struct {
    float magnitude[Bins];
    float power;
    unsigned epoch;
} Spectrum;
typedef struct {
    Spectrum queue[Capacity];
    _Atomic(unsigned) written, consumed, reset;
    // Producer-owned scratch space, prepared once outside the audio callback.
    FFTSetup fft;
    unsigned size, logSize, channels, target, frames, epoch;
    float edge[Bins + 1];
    float *pcm, *window, *work, *power;
    DSPSplitComplex split;
    float scale;
} Envelope;
_Static_assert(ATOMIC_INT_LOCK_FREE == 2, "Audio callback needs lock-free counters");

@interface BlotchFeed : NSObject {
  @public
    Envelope samples;
}
@end
@implementation BlotchFeed
- (void)dealloc {
    if (samples.fft)
        vDSP_destroy_fftsetup(samples.fft);
    free(samples.pcm);
}
@end

// A fixed log axis keeps bass near bar 3 and low mids near bar 4 of 9.
static double FrequencyAt(double position) {
    return 20.0 * pow(15000.0 / 20.0, position);
}

static BOOL Prepare(Envelope *pipe, double rate, unsigned channels) {
    if (!channels || channels > 32 || !isfinite(rate) || rate < 1000 || rate > 384000)
        return NO;
    pipe->channels = channels;
    pipe->target = 2 * lround(rate / 30);
    unsigned logSize = 0;
    while ((1u << logSize) < pipe->target)
        logSize++;
    unsigned size = 1u << logSize;
    pipe->size = size;
    pipe->logSize = logSize;
    pipe->fft = vDSP_create_fftsetup(logSize, kFFTRadix2);
    pipe->pcm = calloc((channels + 4) * size, sizeof(float));
    if (!pipe->fft || !pipe->pcm)
        return NO;
    pipe->window = pipe->pcm + channels * size;
    pipe->work = pipe->window + size;
    pipe->split.realp = pipe->work + size;
    pipe->split.imagp = pipe->split.realp + size / 2;
    pipe->power = pipe->split.imagp + size / 2;
    vDSP_hann_window(pipe->window, pipe->target, vDSP_HANN_DENORM);
    float weight;
    vDSP_sve(pipe->window, 1, &weight, pipe->target);
    pipe->scale = 1.f / (weight * sqrtf(channels));
    // Skip the packed DC/Nyquist bin at zero, including at low sample rates.
    for (unsigned i = 0; i <= Bins; ++i) {
        double hz = FrequencyAt((double)i / Bins);
        pipe->edge[i] = fmax(1, hz * size / rate);
    }
    return YES;
}

// Analyze each channel separately so opposite stereo phases never cancel.
// Overlap two 33 ms blocks for bass resolution. The level meter still
// measures only the newest block, and the update rate remains 30 Hz.
static void Analyze(Envelope *pipe, Spectrum *result) {
    unsigned size = pipe->size;
    float sum = 0, squares;
    for (unsigned ch = 0; ch < pipe->channels; ++ch) {
        const float *channel = pipe->pcm + ch * size;
        vDSP_svesq(channel + pipe->target / 2, 1, &squares, pipe->target / 2);
        sum += squares;
    }
    result->epoch = pipe->epoch;
    result->power = sum / ((pipe->target / 2) * pipe->channels);
    // The previous half may still contain a transient. Skip the transforms
    // only when both halves of every channel are silent.
    if (sum == 0) {
        for (unsigned ch = 0; ch < pipe->channels && sum == 0; ++ch) {
            vDSP_svesq(pipe->pcm + ch * size, 1, &squares, pipe->target / 2);
            sum += squares;
        }
        if (sum == 0) {
            memset(result->magnitude, 0, sizeof result->magnitude);
            return;
        }
    }
    vDSP_vclr(pipe->power, 1, size / 2);
    for (unsigned ch = 0; ch < pipe->channels; ++ch) {
        const float *channel = pipe->pcm + ch * size;
        vDSP_vmul(channel, 1, pipe->window, 1, pipe->work, 1, pipe->target);
        vDSP_ctoz((DSPComplex *)pipe->work, 2, &pipe->split, 1, size / 2);
        vDSP_fft_zrip(pipe->fft, &pipe->split, 1, pipe->logSize, FFT_FORWARD);
        vDSP_zvmags(&pipe->split, 1, pipe->work, 1, size / 2);
        vDSP_vadd(pipe->power, 1, pipe->work, 1, pipe->power, 1, size / 2);
    }
    for (unsigned i = 0; i < Bins; ++i) {
        float peak = 0;
        float left = pipe->edge[i], right = pipe->edge[i + 1];
        unsigned first = ceilf(left), end = MIN(size / 2, ceilf(right));
        if (first == end && right < size / 2 - 1) {
            // Interpolate only between FFT bins. Even a very narrow display
            // band can contain a measured peak which must not be averaged away.
            float mid = .5f * (left + right);
            unsigned j = (unsigned)mid;
            peak = pipe->power[j] + (mid - j) * (pipe->power[j + 1] - pipe->power[j]);
        } else {
            for (unsigned j = first; j < end; ++j) {
                float value = pipe->power[j];
                // Fit a parabola only at a measured local maximum. This
                // reduces level error for tones between adjacent FFT bins.
                if (j > 1 && j + 1 < size / 2 && value > pipe->power[j - 1] && value > pipe->power[j + 1]) {
                    float a = value - pipe->power[j - 1], c = value - pipe->power[j + 1];
                    value += (a - c) * (a - c) / (8 * (a + c));
                }
                peak = fmaxf(peak, value);
            }
        }
        result->magnitude[i] = sqrtf(peak) * pipe->scale;
    }
}
static void Accumulate(Envelope *pipe, const AudioBufferList *buffers) {
    if (!buffers || !pipe->target || !pipe->pcm)
        return;
    unsigned frames = UINT_MAX, channels = 0;
    for (UInt32 i = 0; i < buffers->mNumberBuffers; ++i) {
        const AudioBuffer *b = &buffers->mBuffers[i];
        if (!b->mData || !b->mNumberChannels)
            return;
        channels += b->mNumberChannels;
        frames = MIN(frames, b->mDataByteSize / sizeof(float) / b->mNumberChannels);
    }
    if (channels != pipe->channels)
        return;
    unsigned epoch = atomic_load_explicit(&pipe->reset, memory_order_acquire);
    if (epoch != pipe->epoch) {
        pipe->epoch = epoch;
        pipe->frames = 0;
    }
    for (unsigned start = 0; start < frames;) {
        unsigned n = MIN(frames - start, pipe->target - pipe->frames);
        unsigned ch = 0;
        for (UInt32 i = 0; i < buffers->mNumberBuffers; ++i) {
            const AudioBuffer *b = &buffers->mBuffers[i];
            const float *pcm = (const float *)b->mData + start * b->mNumberChannels;
            for (unsigned c = 0; c < b->mNumberChannels; ++c, ++ch) {
                float *out = pipe->pcm + ch * pipe->size + pipe->frames;
                if (b->mNumberChannels == 1)
                    memcpy(out, pcm, n * sizeof(float));
                else
                    for (unsigned j = 0; j < n; ++j)
                        out[j] = pcm[j * b->mNumberChannels + c];
            }
        }
        start += n;
        pipe->frames += n;
        if (pipe->frames < pipe->target)
            continue;
        unsigned w = atomic_load_explicit(&pipe->written, memory_order_relaxed);
        if (w - atomic_load_explicit(&pipe->consumed, memory_order_acquire) < Capacity) {
            Spectrum *next = &pipe->queue[w % Capacity];
            Analyze(pipe, next);
            if (isfinite(next->power))
                atomic_store_explicit(&pipe->written, w + 1, memory_order_release);
        }
        pipe->frames = pipe->target / 2;
        for (unsigned channel = 0; channel < pipe->channels; channel++) {
            float *pcm = pipe->pcm + channel * pipe->size;
            memcpy(pcm, pcm + pipe->frames, pipe->frames * sizeof(float));
        }
    }
}
static OSStatus HandleAudio(AudioObjectID device, const AudioTimeStamp *now, const AudioBufferList *input,
                            const AudioTimeStamp *inTime, AudioBufferList *output,
                            const AudioTimeStamp *outTime, void *context) {
    Accumulate(context, input);
    return noErr;
}
static OSStatus GetProperty(AudioObjectID object, AudioObjectPropertySelector selector, void *value,
                            UInt32 size) {
    AudioObjectPropertyAddress address = {selector, kAudioObjectPropertyScopeGlobal,
                                          kAudioObjectPropertyElementMain};
    return AudioObjectGetPropertyData(object, &address, 0, NULL, &size, value);
}

// Confine the private tap and aggregate device to a serial queue. Never
// change the default device, attach a microphone or mute a process.
static dispatch_queue_t hardwareQueue;
static AudioObjectID tap, aggregate;
static AudioDeviceIOProcID reader;
static BlotchFeed *outputFeed;
static void CloseTap(void) {
    if (reader) {
        AudioDeviceStop(aggregate, reader);
        AudioDeviceDestroyIOProcID(aggregate, reader);
        reader = NULL;
    }
    if (aggregate) {
        AudioHardwareDestroyAggregateDevice(aggregate);
        aggregate = kAudioObjectUnknown;
    }
    if (tap) {
        AudioHardwareDestroyProcessTap(tap);
        tap = kAudioObjectUnknown;
    }
    outputFeed = nil;
}
static OSStatus OpenTap(BlotchFeed *current, NSArray<NSNumber *> *excluded) {
    CATapDescription *description = [[CATapDescription alloc] initStereoGlobalTapButExcludeProcesses:excluded];
    description.name = @"Blotch output levels";
    description.privateTap = YES;
    description.muteBehavior = CATapUnmuted;
    OSStatus status = AudioHardwareCreateProcessTap(description, &tap);
    if (status != noErr)
        return status;
    AudioStreamBasicDescription format = {0};
    status = GetProperty(tap, kAudioTapPropertyFormat, &format, sizeof(format));
    if (status != noErr)
        return status;
    if (format.mFormatID != kAudioFormatLinearPCM || !(format.mFormatFlags & kAudioFormatFlagIsFloat) ||
        (format.mFormatFlags & kAudioFormatFlagIsBigEndian) || format.mBitsPerChannel != 32)
        return kAudioDeviceUnsupportedFormatError;
    CFStringRef uid = NULL;
    status = GetProperty(tap, kAudioTapPropertyUID, &uid, sizeof(uid));
    if (status != noErr || !uid)
        return status ?: kAudioHardwareUnspecifiedError;
    NSDictionary *config = @{
        @kAudioAggregateDeviceNameKey : description.name,
        @kAudioAggregateDeviceUIDKey : NSUUID.UUID.UUIDString,
        @kAudioAggregateDeviceIsPrivateKey : @YES,
        @kAudioAggregateDeviceTapListKey : @[
            @{@kAudioSubTapUIDKey : CFBridgingRelease(uid),
              @kAudioSubTapDriftCompensationKey : @YES}
        ]
    };
    status = AudioHardwareCreateAggregateDevice((__bridge CFDictionaryRef)config, &aggregate);
    if (status != noErr)
        return status;
    outputFeed = current;
    if (!Prepare(&current->samples, format.mSampleRate, format.mChannelsPerFrame))
        return kAudioHardwareUnspecifiedError;
    status = AudioDeviceCreateIOProcID(aggregate, HandleAudio, &current->samples, &reader);
    if (status != noErr)
        return status;
    return AudioDeviceStart(aggregate, reader);
}

typedef NS_ENUM(int, MeterSource) { MeterOff, MeterFile, MeterOutput };
static MeterSource source;
static ANLocalPlayer *filePlayer;
static NSTimer *timer;
static uint64_t history;
static BOOL valid;
static double lastInput;
static NSUInteger request;
static NSSet<NSNumber *> *probeExcluded;

static BlotchFeed *feed;
static Reading trace[Bins];
static unsigned quietFrames;

// Each tap owns its queue. A late block from an old track or a closed
// device therefore cannot populate the new track's history.
static BOOL ObserveFile(ANLocalPlayer *file, BlotchFeed *current) {
    AVAudioFormat *format = [file.node outputFormatForBus:0];
    if (!Prepare(&current->samples, format.sampleRate, format.channelCount))
        return NO;
    AVAudioFrameCount frames = (AVAudioFrameCount)ceil(format.sampleRate / 10);
    [file.node installTapOnBus:0
                    bufferSize:frames
                        format:nil
                         block:^(AVAudioPCMBuffer *buffer, AVAudioTime *when) {
                             if (buffer.floatChannelData && buffer.frameLength)
                                 Accumulate(&current->samples, buffer.audioBufferList);
                         }];
    return YES;
}
BOOL LocalMeterEnabled(void) {
    return source == MeterFile && timer.valid;
}
BOOL WaveReading(uint64_t *bars) {
    *bars = history;
    return valid;
}
static void Redraw(void) {
    for (ANPane *p in A.panes)
        p.waveView.needsDisplay = YES;
}
void ResetWaveform(void) {
    if (feed) {
        atomic_fetch_add(&feed->samples.reset, 1);
        atomic_store(&feed->samples.consumed, atomic_load(&feed->samples.written));
    }
    memset(trace, 0, sizeof trace);
    history = quietFrames = 0;
    lastInput = 0;
    if (valid) {
        valid = NO;
        Redraw();
    }
}
static void Sample(void) {
    if (!feed)
        return;
    Envelope *pipe = &feed->samples;
    unsigned r = atomic_load_explicit(&pipe->consumed, memory_order_relaxed);
    unsigned w = atomic_load_explicit(&pipe->written, memory_order_acquire);
    double now = CACurrentMediaTime();
    if (w == r || (source == MeterFile && !filePlayer.playing)) {
        if (valid && now - lastInput > .16)
            ResetWaveform();
        return;
    }
    // AVAudioEngine can batch three readings. Deliver them at 30 Hz,
    // skipping old readings if the main thread has fallen behind.
    if (w - r == Capacity) {
        ResetWaveform();
        return;
    }
    if (w - r > 4)
        r = w - 1;
    Spectrum frame = pipe->queue[r % Capacity];
    atomic_store_explicit(&pipe->consumed, r + 1, memory_order_release);
    if (frame.epoch != atomic_load(&pipe->reset))
        return;
    BOOL silent = valid && quietFrames >= 3;
    quietFrames = frame.power < 1e-8f ? MIN(3, quietFrames + 1) : 0;
    lastInput = now;
    valid = YES;
    double db = 10 * log10(MAX(frame.power, 1e-16));
    history = an_wave_step(history, (uint64_t)lround(fmax(0, -db * 10)));
    if (quietFrames >= 3) {
        if (silent)
            return;
        memset(trace, 0, sizeof trace);
    } else {
        // Smooth only the amplitude at the same frequency. A band can
        // rise or fall, but its value never moves into a neighboring band.
        for (unsigned i = 0; i < Bins; ++i) {
            float old = trace[i].high;
            float level = frame.magnitude[i];
            float amplitude = old + (level - old) * (level > old ? .94f : .62f);
            trace[i] = (Reading){amplitude, amplitude, amplitude * .707107f};
        }
    }
    Redraw();
}

static void FillPill(NSRect frame, CGFloat radius, NSColor *color) {
    [color setFill];
    [[NSBezierPath bezierPathWithRoundedRect:frame xRadius:radius yRadius:radius] fill];
}

// Aggregate the same measured frequency bands for all three views. A fixed gain
// curve keeps quiet material visible without amplifying silence or making
// every track as tall as the loudest one.
static float Gain(float value, BOOL systemOutput) {
    // Fixed -80…0 dB scale. Quiet system output can still lift a bar above
    // its rounded cap. A steady tone cannot change gain from frame to frame.
    if (value <= .0001f)
        return 0;
    float db = 1 + .25f * log10f(fminf(1, value));
    // The system mix can arrive tens of dB below a player tap. Keep its
    // floor and full scale fixed while giving quiet transients more travel.
    return systemOutput ? db * (.85f + .15f * db) : db * db;
}
static BOOL DrawEnvelope(const Reading *points, NSString *style, NSRect frame, BOOL systemOutput) {
    CGFloat x = NSMinX(frame), y = NSMidY(frame), w = NSWidth(frame), h = NSHeight(frame) / 2;
    BOOL dense = [style isEqual:@"Dense"], contour = [style isEqual:@"Contour"];
    // Reduce the number of visible bars, not the FFT resolution. Every
    // measured band still contributes, including both ends of the spectrum.
    int n = dense ? Bins : contour ? 48 : w <= 24 ? 5 : w <= 36 ? 7 : 9;
    // Apply the subsonic roll-off to measured amplitude before mapping
    // to dB. A fixed multiplier on final height always produced a ramp.
    static float weight[2 * Bins];
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        for (unsigned j = 0; j < 2 * Bins; j++) {
            double hz = FrequencyAt((double)j / (2 * Bins));
            weight[j] = hz * hz / (hz * hz + 32 * 32);
        }
    });
    Reading b[Bins] = {0};
    for (int i = 0; i < n; i++) {
        int start = i * Bins / n, end = (i + 1) * Bins / n;
        // Split the lowest pair at 50 Hz so the sub-bass peak doesn't
        // straddle both bars. The other seven retain their frequencies.
        if (!dense && !contour && n == 9) {
            if (i == 0)
                end = 23;
            if (i == 1)
                start = 23;
        }
        for (int j = start; j < end; j++) {
            b[i].high = fmaxf(b[i].high, points[j].high);
            b[i].low = fmaxf(b[i].low, points[j].low);
            b[i].energy += points[j].energy * points[j].energy;
        }
        float scale = weight[start + end];
        b[i].high = Gain(scale * b[i].high, systemOutput);
        b[i].low = Gain(scale * b[i].low, systemOutput);
        b[i].energy = Gain(scale * sqrtf(b[i].energy / (end - start)), systemOutput);
    }
    NSColor *red = [NSColor colorWithSRGBRed:1 green:20. / 255 blue:52. / 255 alpha:1];
    CGFloat step = w / n;
    float peak = 0;
    for (int i = 0; i < n; i++)
        peak = fmaxf(peak, fmaxf(b[i].high, b[i].low));
    if (peak < .001)
        return NO;
    [NSGraphicsContext saveGraphicsState];
    [NSBezierPath clipRect:frame];
    if (dense) {
        NSBezierPath *outline = [NSBezierPath bezierPath];
        [outline moveToPoint:NSMakePoint(x, y)];
        for (int i = 0; i < n; i++)
            [outline lineToPoint:NSMakePoint(x + step * (i + .5), y - MAX(.35, h * powf(b[i].high, .68)))];
        for (int i = n - 1; i >= 0; i--)
            [outline lineToPoint:NSMakePoint(x + step * (i + .5), y + MAX(.35, h * powf(b[i].low, .68)))];
        [outline closePath];
        [[red colorWithAlphaComponent:.70] setFill];
        [outline fill];
        NSBezierPath *body = [NSBezierPath bezierPath];
        [body moveToPoint:NSMakePoint(x, y)];
        for (int i = 0; i < n; i++)
            [body lineToPoint:NSMakePoint(x + step * (i + .5), y - h * powf(b[i].energy, .75))];
        for (int i = n - 1; i >= 0; i--)
            [body lineToPoint:NSMakePoint(x + step * (i + .5), y + h * powf(b[i].energy, .75))];
        [body closePath];
        [red setFill];
        [body fill];
        FillPill(NSMakeRect(x, y - .4, w, .8), .4, red);
    } else if (!contour) {
        CGFloat bw = MIN(3.16, step * .62);
        for (int i = 0; i < n; i++) {
            CGFloat a = .65 * fmaxf(b[i].high, b[i].low) + .35 * b[i].energy;
            CGFloat d = MAX(bw, 2 * h * powf(a, .88));
            FillPill(NSMakeRect(x + (i + .5) * step - bw / 2, y - d / 2, bw, d), bw * .5,
                     a > .003 ? red : [red colorWithAlphaComponent:.38]);
        }
    } else {
        CGFloat v[48];
        for (int i = 0; i < n; i++) {
            float rms = b[i].energy * .66 + (b[MAX(0, i - 1)].energy + b[MIN(n - 1, i + 1)].energy) * .17;
            v[i] = h * MIN(.94, powf(rms * 1.25, .78));
        }
        NSBezierPath *outer = [NSBezierPath bezierPath];
        for (int side = -1; side <= 1; side += 2) {
            int j = side == -1 ? 0 : n - 1;
            NSPoint start = NSMakePoint(x + (side == -1 ? 0 : w), y + side * v[j]);
            if (side == -1)
                [outer moveToPoint:start];
            else
                [outer lineToPoint:start];
            for (int i = 0; i < n - 1; i++) {
                int next = j - side;
                CGFloat mid = x + step * (.5 + .5 * (j + next));
                [outer curveToPoint:NSMakePoint(x + step * (next + .5), y + side * v[next])
                      controlPoint1:NSMakePoint(mid, y + side * v[j])
                      controlPoint2:NSMakePoint(mid, y + side * v[next])];
                j = next;
            }
        }
        [outer closePath];
        [[red colorWithAlphaComponent:.29] setFill];
        [outer fill];
        [red setStroke];
        outer.lineWidth = MAX(1.1, w * .009);
        outer.lineJoinStyle = NSLineJoinStyleRound;
        [outer stroke];
    }
    [NSGraphicsContext restoreGraphicsState];
    return YES;
}
// Settings only. The 504-byte thumbnail holds peaks and RMS derived from
// the nonmusical design fixture. Never substitute it for missing live data.
void DrawWaveSample(NSRect frame, NSString *style) {
    static Reading sample[Bins];
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSData *data = [NSData dataWithContentsOfURL:[NSBundle.mainBundle URLForResource:@"Waveform"
                                                                           withExtension:@"dat"]];
        if (data.length != Bins * 3)
            return;
        const uint8_t *v = data.bytes;
        for (unsigned i = 0; i < Bins; ++i, v += 3)
            sample[i] = (Reading){v[0] / 255.f, v[1] / 255.f, v[2] / 255.f};
    });
    DrawEnvelope(sample, style, frame, NO);
}
BOOL DrawLiveWave(NSRect frame, NSString *style) {
    if (!valid)
        return NO;
    return DrawEnvelope(trace, style, frame, source == MeterOutput);
}

static void StartTimer(void) {
    timer = [NSTimer timerWithTimeInterval:1. / 30
                                   repeats:YES
                                     block:^(NSTimer *t) {
                                         Sample();
                                     }];
    timer.tolerance = .004;
    [NSRunLoop.mainRunLoop addTimer:timer forMode:NSRunLoopCommonModes];
}
static void SetSource(MeterSource next, ANLocalPlayer *file) {
    if (source == next && file == filePlayer)
        return;
    NSUInteger ticket = ++request;
    [timer invalidate];
    if (filePlayer && timer)
        [filePlayer.node removeTapOnBus:0];
    timer = nil;
    filePlayer = file;
    if (source == MeterOutput)
        dispatch_async(hardwareQueue, ^{
            CloseTap();
        });
    source = next;
    BlotchFeed *current = next == MeterOff ? nil : [BlotchFeed new];
    feed = current;
    ResetWaveform();
    if (source == MeterFile) {
        if (ObserveFile(file, current))
            StartTimer();
    } else if (source == MeterOutput) {
        if (!hardwareQueue)
            hardwareQueue = dispatch_queue_create("dev.blotch.app.output", DISPATCH_QUEUE_SERIAL);
        NSArray *excluded = probeExcluded.allObjects ?: @[];
        dispatch_async(hardwareQueue, ^{
            OSStatus status = OpenTap(current, excluded);
            if (status != noErr)
                CloseTap();
            dispatch_async(dispatch_get_main_queue(), ^{
                if (ticket != request)
                    return;
                A.data[@"tapStatus"] = @(status);
                if (status == noErr)
                    StartTimer();
                else if (A.testing)
                    printf("Core Audio status=%d\n", (int)status);
            });
        });
    }
}
static BOOL watchOutput;
void SyncWaveform(void) {
    BOOL visible = NO;
    for (ANPane *p in A.panes)
        if (p.waveView) {
            visible = YES;
            break;
        }
    ANLocalPlayer *file = LocalMeterPlayer();
    if (!visible || A.locked || A.screensAsleep)
        SetSource(MeterOff, nil);
    else if (file && file.playing)
        SetSource(MeterFile, file);
    else if (watchOutput &&
             ([A.data[@"audioRunning"] boolValue] || (!file && [A.data[@"music"][@"playing"] boolValue])))
        SetSource(MeterOutput, nil);
    else
        SetSource(MeterOff, nil);
}

// Some browsers emit audio without publishing a Now Playing title. Listen
// for output activity changes, without polling titles, devices or the mic.
static AudioObjectPropertyAddress processes = {
    kAudioHardwarePropertyProcessObjectList, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain};
// A new audio queue can publish only the general running event. Always
// read the output flag so an input-only process cannot start the meter.
static const AudioObjectPropertyAddress activity[] = {
    {kAudioProcessPropertyIsRunning, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain},
    {kAudioProcessPropertyIsRunningOutput, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain}};
static NSSet<NSNumber *> *watched;
static AudioObjectPropertyListenerBlock devicesChanged, activityChanged;

static void CheckOutput(void) {
    BOOL playing = NO;
    pid_t probePID = A.testing ? [A.data[@"probePID"] intValue] : 0;
    for (NSNumber *value in watched) {
        if ([probeExcluded containsObject:value])
            continue;
        UInt32 flag = 0;
        AudioObjectID object = value.unsignedIntValue;
        if (GetProperty(object, kAudioProcessPropertyIsRunningOutput, &flag, sizeof(flag)) == noErr && flag) {
            playing = YES;
            if (!probePID)
                break;
            pid_t pid = 0;
            if (GetProperty(object, kAudioProcessPropertyPID, &pid, sizeof(pid)) == noErr && pid == probePID)
                A.data[@"probeDetected"] = @YES;
        }
    }
    if (playing == [A.data[@"audioRunning"] boolValue])
        return;
    A.data[@"audioRunning"] = @(playing);
    if (![A.data[@"music"][@"playing"] boolValue])
        for (ANPane *p in A.panes.copy)
            if (p.overlay && ![p.state[@"expanded"] boolValue] && p.window.isVisible)
                [p render];
}
static void WatchPlayers(void) {
    NSMutableSet<NSNumber *> *next = [NSMutableSet set];
    UInt32 bytes = 0;
    if (watchOutput &&
        AudioObjectGetPropertyDataSize(kAudioObjectSystemObject, &processes, 0, NULL, &bytes) == noErr &&
        bytes) {
        NSMutableData *list = [NSMutableData dataWithLength:bytes];
        AudioObjectID *objects = list.mutableBytes;
        if (GetProperty(kAudioObjectSystemObject, processes.mSelector, objects, bytes) == noErr)
            for (NSUInteger i = 0; i < bytes / sizeof(AudioObjectID); i++) {
                pid_t pid = 0;
                if (GetProperty(objects[i], kAudioProcessPropertyPID, &pid, sizeof(pid)) != noErr ||
                    pid == getpid())
                    continue;
                NSNumber *value = @(objects[i]);
                if (![watched containsObject:value])
                    for (size_t j = 0; j < sizeof(activity) / sizeof(*activity); ++j)
                        AudioObjectAddPropertyListenerBlock(objects[i], &activity[j], dispatch_get_main_queue(),
                                                            activityChanged);
                [next addObject:value];
            }
    }
    for (NSNumber *value in watched) {
        AudioObjectID object = value.unsignedIntValue;
        if (![next containsObject:value] && AudioObjectHasProperty(object, &activity[0]))
            for (size_t j = 0; j < sizeof(activity) / sizeof(*activity); ++j)
                AudioObjectRemovePropertyListenerBlock(object, &activity[j], dispatch_get_main_queue(),
                                                       activityChanged);
    }
    watched = next;
    // Isolate the afplay test from apps already playing on the owner's Mac.
    // Keep this first snapshot across tap restarts so the test player is
    // never excluded. Normal playback always measures the full Mac mix.
    if (!watchOutput)
        probeExcluded = nil;
    else if (A.testing && !probeExcluded && [A.data[@"checkOutput"] boolValue]) {
        probeExcluded = watched.copy;
        printf("Output test excludes %lu pre-existing Core Audio clients\n",
               (unsigned long)probeExcluded.count);
    }
    CheckOutput();
}
static void SetWatching(BOOL enabled) {
    if (enabled == watchOutput)
        return;
    watchOutput = enabled;
    if (enabled) {
        activityChanged = ^(UInt32 n, const AudioObjectPropertyAddress *addresses) {
            CheckOutput();
        };
        devicesChanged = ^(UInt32 n, const AudioObjectPropertyAddress *addresses) {
            WatchPlayers();
        };
        AudioObjectAddPropertyListenerBlock(kAudioObjectSystemObject, &processes, dispatch_get_main_queue(),
                                            devicesChanged);
    } else {
        AudioObjectRemovePropertyListenerBlock(kAudioObjectSystemObject, &processes, dispatch_get_main_queue(),
                                               devicesChanged);
    }
    WatchPlayers();
}
void ConfigureWaveform(void) {
    SetWatching((!A.testing || [A.data[@"checkOutput"] boolValue]) &&
                !A.locked && !A.screensAsleep && On(@"waveform"));
    SyncWaveform();
}
void StopWaveform(void) {
    SetWatching(NO);
    SetSource(MeterOff, nil);
}

// Feed the same real-time entry point used by Core Audio without opening a
// device. Inverted channels must not cancel. Missing buffers are not silence.
BOOL CheckOutputPower(void) {
    if (source != MeterOff || !A.testing)
        return NO;
    BlotchFeed *test = [BlotchFeed new];
    Envelope *pipe = &test->samples;
    if (!Prepare(pipe, 48000, 2))
        return NO;
    float samples[3200];
    AudioBufferList input = {.mNumberBuffers = 1, .mBuffers = {{2, sizeof samples, samples}}};
    for (int i = 0; i < 1600; i++) {
        samples[2 * i] = .5f * sinf(2 * M_PI * 300 * i / 48000);
        samples[2 * i + 1] = -samples[2 * i];
    }
    HandleAudio(0, NULL, &input, NULL, NULL, NULL, pipe);
    HandleAudio(0, NULL, &input, NULL, NULL, NULL, pipe);
    Spectrum r = pipe->queue[0];
    unsigned peak = 0;
    for (unsigned i = 1; i < Bins; ++i)
        if (r.magnitude[i] > r.magnitude[peak])
            peak = i;
    printf("Stereo 300 Hz power=%.4f peak band=%u amplitude=%.4f\n", r.power, peak, r.magnitude[peak]);
    BOOL ok = pipe->written == 1 && fabs(r.power - .125) < .001 &&
              fabs(FrequencyAt((peak + .5) / Bins) - 300) < 20 && fabs(r.magnitude[peak] - .5) < .03 &&
              r.magnitude[120] < .001;
    memset(samples, 0, sizeof samples);
    HandleAudio(0, NULL, &input, NULL, NULL, NULL, pipe);
    HandleAudio(0, NULL, NULL, NULL, NULL, NULL, pipe);
    BOOL tail = pipe->written == 2 && pipe->queue[1].power == 0 && pipe->queue[1].magnitude[peak] > 0;
    // A completely silent window should leave the FFT scratch space untouched.
    pipe->work[0] = .5f;
    HandleAudio(0, NULL, &input, NULL, NULL, NULL, pipe);
    BOOL quiet = pipe->written == 3 && pipe->queue[2].power == 0 && pipe->queue[2].magnitude[peak] == 0 &&
                 pipe->work[0] == .5f;
    BOOL calibrated = Gain(0, YES) == 0 && Gain(.0001f, YES) == 0 && Gain(1, YES) == 1 &&
                      Gain(.004f, YES) > Gain(.004f, NO) + .15f && Gain(.004f, YES) < Gain(.04f, YES);
    return ok && tail && quiet && calibrated;
}
