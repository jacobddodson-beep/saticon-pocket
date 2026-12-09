#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

typedef void (^MPEG2FrameCallback)(const uint8_t *yData, int yStride,
                                   const uint8_t *cbData, int cbStride,
                                   const uint8_t *crData, int crStride,
                                   int width, int height);

typedef void (^MPEG2AudioCallback)(const float *monoSamples, int sampleCount, int sampleRate, NSString *codecName);

/// Thin Objective-C bridge wrapping FFmpeg's libavformat/libavcodec for low-latency
/// live UDP MPEG-2 Program Stream decoding (22 Mbps All-Intra IMX video + embedded RCA audio from Sony VRD-MC3).
@interface MPEG2DecoderBridge : NSObject

@property (nonatomic, readonly) BOOL hasLibavcodec;

- (void)startUDPPort:(int)port
             onFrame:(MPEG2FrameCallback)callback
             onAudio:(nullable MPEG2AudioCallback)audioCallback
            onStatus:(void (^)(NSString *status))statusCallback;
- (void)stop;

@end

NS_ASSUME_NONNULL_END
