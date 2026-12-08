#import "MPEG2DecoderBridge.h"

#if __has_include(<Libavformat/avformat.h>)
  #define HAS_FFMPEG 1
  #import <Libavformat/avformat.h>
  #import <Libavcodec/avcodec.h>
  #import <Libavutil/avutil.h>
#elif __has_include(<libavformat/avformat.h>)
  #define HAS_FFMPEG 1
  #import <libavformat/avformat.h>
  #import <libavcodec/avcodec.h>
  #import <libavutil/avutil.h>
#else
  #define HAS_FFMPEG 0
#endif

@interface MPEG2DecoderBridge ()
@property (atomic, assign) BOOL running;
@property (nonatomic, strong) dispatch_queue_t decodeQueue;
@end

@implementation MPEG2DecoderBridge

- (instancetype)init {
    if (self = [super init]) {
        _decodeQueue = dispatch_queue_create("com.saticon.mpeg2decode", DISPATCH_QUEUE_SERIAL);
    }
    return self;
}

- (BOOL)hasLibavcodec {
    return HAS_FFMPEG ? YES : NO;
}

- (void)stop {
    self.running = NO;
}

- (void)startUDPPort:(int)port
             onFrame:(MPEG2FrameCallback)callback
            onStatus:(void (^)(NSString *status))statusCallback {
    self.running = YES;
    __weak typeof(self) weakSelf = self;

    dispatch_async(self.decodeQueue, ^{
#if HAS_FFMPEG
        avformat_network_init();
        while (weakSelf.running) {
            NSString *url = [NSString stringWithFormat:@"udp://0.0.0.0:%d?fifo_size=5000000&overrun_nonfatal=1&timeout=2000000", port];
            AVFormatContext *fmtCtx = avformat_alloc_context();
            AVDictionary *opts = NULL;
            av_dict_set(&opts, "fflags", "nobuffer", 0);
            av_dict_set(&opts, "flags", "low_delay", 0);
            av_dict_set(&opts, "probesize", "500000", 0);
            av_dict_set(&opts, "analyzeduration", "500000", 0);

            const AVInputFormat *mpegFmt = av_find_input_format("mpeg");
            if (statusCallback) statusCallback([NSString stringWithFormat:@"Listening on UDP :%d for VRD-MC3...", port]);

            int ret = avformat_open_input(&fmtCtx, url.UTF8String, mpegFmt, &opts);
            av_dict_free(&opts);
            if (ret < 0) {
                avformat_free_context(fmtCtx);
                usleep(500000);
                continue;
            }

            if (avformat_find_stream_info(fmtCtx, NULL) < 0) {
                avformat_close_input(&fmtCtx);
                continue;
            }

            int vIdx = av_find_best_stream(fmtCtx, AVMEDIA_TYPE_VIDEO, -1, -1, NULL, 0);
            if (vIdx < 0) {
                avformat_close_input(&fmtCtx);
                continue;
            }

            const AVCodec *codec = avcodec_find_decoder(AV_CODEC_ID_MPEG2VIDEO);
            AVCodecContext *decCtx = avcodec_alloc_context3(codec);
            avcodec_parameters_to_context(decCtx, fmtCtx->streams[vIdx]->codecpar);
            decCtx->thread_count = 4;
            decCtx->flags |= AV_CODEC_FLAG_LOW_DELAY;

            if (avcodec_open2(decCtx, codec, NULL) < 0) {
                avcodec_free_context(&decCtx);
                avformat_close_input(&fmtCtx);
                continue;
            }

            if (statusCallback) statusCallback(@"LIVE — Locked 720x480i MPEG-2 from VRD-MC3!");

            AVPacket *pkt = av_packet_alloc();
            AVFrame *frame = av_frame_alloc();

            while (weakSelf.running && av_read_frame(fmtCtx, pkt) >= 0) {
                if (pkt->stream_index == vIdx) {
                    if (avcodec_send_packet(decCtx, pkt) == 0) {
                        while (avcodec_receive_frame(decCtx, frame) == 0) {
                            if (frame->width == 720 && frame->height == 480 &&
                                frame->data[0] && frame->data[1] && frame->data[2]) {
                                callback(frame->data[0], frame->linesize[0],
                                         frame->data[1], frame->linesize[1],
                                         frame->data[2], frame->linesize[2],
                                         frame->width, frame->height);
                            }
                        }
                    }
                }
                av_packet_unref(pkt);
            }

            av_frame_free(&frame);
            av_packet_free(&pkt);
            avcodec_free_context(&decCtx);
            avformat_close_input(&fmtCtx);
        }
#else
        if (statusCallback) statusCallback(@"Demo Mode (link FFmpegKit Libavcodec for live UDP MPEG-2)");
#endif
    });
}

@end
