#import "MPEG2DecoderBridge.h"
#include <math.h>
#include <stdlib.h>
#include <unistd.h>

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

#if HAS_FFMPEG
/// Opens any audio decoder (AC-3, MP2, DVD LPCM, AAC) embedded inside the VRD-MC3 MPEG-2 Program Stream.
static AVCodecContext *openAudioDecoderForStream(AVStream *stream, NSString **outName) {
    if (!stream || !stream->codecpar || stream->codecpar->codec_type != AVMEDIA_TYPE_AUDIO) {
        return NULL;
    }
    const AVCodec *aCodec = avcodec_find_decoder(stream->codecpar->codec_id);
    if (!aCodec) return NULL;
    AVCodecContext *ctx = avcodec_alloc_context3(aCodec);
    if (!ctx) return NULL;
    if (avcodec_parameters_to_context(ctx, stream->codecpar) < 0) {
        avcodec_free_context(&ctx);
        return NULL;
    }
    if (avcodec_open2(ctx, aCodec, NULL) < 0) {
        avcodec_free_context(&ctx);
        return NULL;
    }
    if (outName) {
        *outName = [NSString stringWithUTF8String:(aCodec->name ? aCodec->name : "pcm")].uppercaseString;
    }
    return ctx;
}

/// Frame-level stereo/mono channel mode selector: eliminates per-sample zero-crossing 3 dB jump distortion
/// while still preserving full 0 dB level when a mono 1983 Saticon RCA is plugged into only Left or Right!
typedef struct {
    float envL;
    float envR;
} VRDChannelEnvState;

static int chooseChannelMode(float frameMaxL, float frameMaxR, VRDChannelEnvState *st) {
    // Fast attack, slow 2-second decay envelope so quiet speech pauses never flip channel mode!
    st->envL = (frameMaxL > st->envL) ? frameMaxL : (st->envL * 0.96f + frameMaxL * 0.04f);
    st->envR = (frameMaxR > st->envR) ? frameMaxR : (st->envR * 0.96f + frameMaxR * 0.04f);
    if (st->envR < 0.001f && st->envL >= 0.002f) return 1; // Left-only mono RCA
    if (st->envL < 0.001f && st->envR >= 0.002f) return 2; // Right-only mono RCA
    return 0; // Stereo / Dual-mono sum
}

static int avioInterruptCallback(void *opaque) {
    MPEG2DecoderBridge *bridge = (__bridge MPEG2DecoderBridge *)opaque;
    return (bridge && bridge.running) ? 0 : 1;
}

/// Converts any decoded FFmpeg audio AVFrame (FLTP, FLT, S16P, S16, S32P, S32 — mono or stereo)
/// cleanly into centered mono float32 (-1..1) with zero per-sample zero-crossing clicks!
static int extractMonoFloatFromAVFrame(AVFrame *aFrame, float *outBuf, int maxSamples, VRDChannelEnvState *envState) {
    if (!aFrame || aFrame->nb_samples <= 0 || !aFrame->data[0]) return 0;
    int n = aFrame->nb_samples;
    if (n > maxSamples) n = maxSamples;
#if LIBAVUTIL_VERSION_INT >= AV_VERSION_INT(57, 28, 100)
    int ch = aFrame->ch_layout.nb_channels;
#else
    int ch = aFrame->channels;
#endif
    if (ch < 1) ch = 1;
    enum AVSampleFormat fmt = (enum AVSampleFormat)aFrame->format;

    switch (fmt) {
        case AV_SAMPLE_FMT_FLTP: {
            const float *c0 = (const float *)aFrame->data[0];
            const float *c1 = (ch >= 2 && aFrame->data[1]) ? (const float *)aFrame->data[1] : NULL;
            if (!c1) {
                for (int i = 0; i < n; i++) outBuf[i] = c0[i];
                return n;
            }
            float maxL = 0.0f, maxR = 0.0f;
            for (int i = 0; i < n; i++) {
                float al = fabsf(c0[i]), ar = fabsf(c1[i]);
                if (al > maxL) maxL = al;
                if (ar > maxR) maxR = ar;
            }
            int mode = chooseChannelMode(maxL, maxR, envState);
            if (mode == 1) { for (int i = 0; i < n; i++) outBuf[i] = c0[i]; }
            else if (mode == 2) { for (int i = 0; i < n; i++) outBuf[i] = c1[i]; }
            else { for (int i = 0; i < n; i++) outBuf[i] = (c0[i] + c1[i]) * 0.7071f; }
            return n;
        }
        case AV_SAMPLE_FMT_FLT: {
            const float *p = (const float *)aFrame->data[0];
            if (ch < 2) {
                for (int i = 0; i < n; i++) outBuf[i] = p[i];
                return n;
            }
            float maxL = 0.0f, maxR = 0.0f;
            for (int i = 0; i < n; i++) {
                float al = fabsf(p[i * ch]), ar = fabsf(p[i * ch + 1]);
                if (al > maxL) maxL = al;
                if (ar > maxR) maxR = ar;
            }
            int mode = chooseChannelMode(maxL, maxR, envState);
            if (mode == 1) { for (int i = 0; i < n; i++) outBuf[i] = p[i * ch]; }
            else if (mode == 2) { for (int i = 0; i < n; i++) outBuf[i] = p[i * ch + 1]; }
            else { for (int i = 0; i < n; i++) outBuf[i] = (p[i * ch] + p[i * ch + 1]) * 0.7071f; }
            return n;
        }
        case AV_SAMPLE_FMT_S16P: {
            const int16_t *c0 = (const int16_t *)aFrame->data[0];
            const int16_t *c1 = (ch >= 2 && aFrame->data[1]) ? (const int16_t *)aFrame->data[1] : NULL;
            const float inv = 1.0f / 32768.0f;
            if (!c1) {
                for (int i = 0; i < n; i++) outBuf[i] = (float)c0[i] * inv;
                return n;
            }
            float maxL = 0.0f, maxR = 0.0f;
            for (int i = 0; i < n; i++) {
                float al = fabsf((float)c0[i] * inv), ar = fabsf((float)c1[i] * inv);
                if (al > maxL) maxL = al;
                if (ar > maxR) maxR = ar;
            }
            int mode = chooseChannelMode(maxL, maxR, envState);
            if (mode == 1) { for (int i = 0; i < n; i++) outBuf[i] = (float)c0[i] * inv; }
            else if (mode == 2) { for (int i = 0; i < n; i++) outBuf[i] = (float)c1[i] * inv; }
            else { for (int i = 0; i < n; i++) outBuf[i] = ((float)c0[i] + (float)c1[i]) * (inv * 0.7071f); }
            return n;
        }
        case AV_SAMPLE_FMT_S16: {
            const int16_t *p = (const int16_t *)aFrame->data[0];
            const float inv = 1.0f / 32768.0f;
            if (ch < 2) {
                for (int i = 0; i < n; i++) outBuf[i] = (float)p[i] * inv;
                return n;
            }
            float maxL = 0.0f, maxR = 0.0f;
            for (int i = 0; i < n; i++) {
                float al = fabsf((float)p[i * ch] * inv), ar = fabsf((float)p[i * ch + 1] * inv);
                if (al > maxL) maxL = al;
                if (ar > maxR) maxR = ar;
            }
            int mode = chooseChannelMode(maxL, maxR, envState);
            if (mode == 1) { for (int i = 0; i < n; i++) outBuf[i] = (float)p[i * ch] * inv; }
            else if (mode == 2) { for (int i = 0; i < n; i++) outBuf[i] = (float)p[i * ch + 1] * inv; }
            else { for (int i = 0; i < n; i++) outBuf[i] = ((float)p[i * ch] + (float)p[i * ch + 1]) * (inv * 0.7071f); }
            return n;
        }
        case AV_SAMPLE_FMT_S32P: {
            const int32_t *c0 = (const int32_t *)aFrame->data[0];
            const int32_t *c1 = (ch >= 2 && aFrame->data[1]) ? (const int32_t *)aFrame->data[1] : NULL;
            const float inv = 1.0f / 2147483648.0f;
            if (!c1) {
                for (int i = 0; i < n; i++) outBuf[i] = (float)c0[i] * inv;
                return n;
            }
            float maxL = 0.0f, maxR = 0.0f;
            for (int i = 0; i < n; i++) {
                float al = fabsf((float)c0[i] * inv), ar = fabsf((float)c1[i] * inv);
                if (al > maxL) maxL = al;
                if (ar > maxR) maxR = ar;
            }
            int mode = chooseChannelMode(maxL, maxR, envState);
            if (mode == 1) { for (int i = 0; i < n; i++) outBuf[i] = (float)c0[i] * inv; }
            else if (mode == 2) { for (int i = 0; i < n; i++) outBuf[i] = (float)c1[i] * inv; }
            else { for (int i = 0; i < n; i++) outBuf[i] = ((float)c0[i] + (float)c1[i]) * (inv * 0.7071f); }
            return n;
        }
        case AV_SAMPLE_FMT_S32: {
            const int32_t *p = (const int32_t *)aFrame->data[0];
            const float inv = 1.0f / 2147483648.0f;
            if (ch < 2) {
                for (int i = 0; i < n; i++) outBuf[i] = (float)p[i] * inv;
                return n;
            }
            float maxL = 0.0f, maxR = 0.0f;
            for (int i = 0; i < n; i++) {
                float al = fabsf((float)p[i * ch] * inv), ar = fabsf((float)p[i * ch + 1] * inv);
                if (al > maxL) maxL = al;
                if (ar > maxR) maxR = ar;
            }
            int mode = chooseChannelMode(maxL, maxR, envState);
            if (mode == 1) { for (int i = 0; i < n; i++) outBuf[i] = (float)p[i * ch] * inv; }
            else if (mode == 2) { for (int i = 0; i < n; i++) outBuf[i] = (float)p[i * ch + 1] * inv; }
            else { for (int i = 0; i < n; i++) outBuf[i] = ((float)p[i * ch] + (float)p[i * ch + 1]) * (inv * 0.7071f); }
            return n;
        }
        default:
            return 0;
    }
}
#endif

- (void)startUDPPort:(int)port
             onFrame:(MPEG2FrameCallback)callback
             onAudio:(nullable MPEG2AudioCallback)audioCallback
            onStatus:(void (^)(NSString *status))statusCallback {
    self.running = YES;
    __weak typeof(self) weakSelf = self;

    dispatch_async(self.decodeQueue, ^{
#if HAS_FFMPEG
        avformat_network_init();
        const int kMaxAudioSamples = 8192;
        float *monoAudioBuf = (float *)malloc(sizeof(float) * kMaxAudioSamples);
        VRDChannelEnvState envState = { 0.0f, 0.0f };

        while (weakSelf.running) {
            MPEG2DecoderBridge *strongSelf = weakSelf;
            if (!strongSelf) break;
            NSString *url = [NSString stringWithFormat:@"udp://0.0.0.0:%d?fifo_size=5000000&overrun_nonfatal=1&timeout=2000000", port];
            AVFormatContext *fmtCtx = avformat_alloc_context();
            if (!fmtCtx) { usleep(250000); continue; }
            fmtCtx->interrupt_callback.callback = avioInterruptCallback;
            fmtCtx->interrupt_callback.opaque = (__bridge void *)strongSelf;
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
                if (fmtCtx) avformat_free_context(fmtCtx);
                usleep(350000);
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
            AVCodecContext *decCtx = codec ? avcodec_alloc_context3(codec) : NULL;
            if (!codec || !decCtx || avcodec_parameters_to_context(decCtx, fmtCtx->streams[vIdx]->codecpar) < 0) {
                if (decCtx) avcodec_free_context(&decCtx);
                avformat_close_input(&fmtCtx);
                continue;
            }
            decCtx->thread_count = 4;
            decCtx->flags |= AV_CODEC_FLAG_LOW_DELAY;

            if (avcodec_open2(decCtx, codec, NULL) < 0) {
                avcodec_free_context(&decCtx);
                avformat_close_input(&fmtCtx);
                continue;
            }

            // Also probe embedded VRD-MC3 RCA audio stream (AC-3 / MP2 / LPCM) if already discovered!
            int aIdx = av_find_best_stream(fmtCtx, AVMEDIA_TYPE_AUDIO, -1, -1, NULL, 0);
            AVCodecContext *aDecCtx = NULL;
            NSString *aCodecName = @"AC3";
            if (aIdx >= 0) {
                aDecCtx = openAudioDecoderForStream(fmtCtx->streams[aIdx], &aCodecName);
            }

            if (statusCallback) {
                NSString *audTag = aDecCtx ? [NSString stringWithFormat:@" + %@ AUDIO", aCodecName] : @"";
                statusCallback([NSString stringWithFormat:@"LIVE — 720x480i MPEG-2%@ from VRD-MC3!", audTag]);
            }

            AVPacket *pkt = av_packet_alloc();
            AVFrame *frame = av_frame_alloc();
            AVFrame *aFrame = av_frame_alloc();

            while (weakSelf.running && av_read_frame(fmtCtx, pkt) >= 0) {
                if (pkt->stream_index == vIdx) {
                    if (avcodec_send_packet(decCtx, pkt) == 0) {
                        while (avcodec_receive_frame(decCtx, frame) == 0) {
                            BOOL isYUV420 = (frame->format == AV_PIX_FMT_YUV420P || frame->format == AV_PIX_FMT_YUVJ420P);
                            if (isYUV420 && frame->width == 720 && frame->height == 480 &&
                                frame->linesize[0] >= 720 && frame->linesize[1] >= 360 && frame->linesize[2] >= 360 &&
                                frame->data[0] && frame->data[1] && frame->data[2]) {
                                callback(frame->data[0], frame->linesize[0],
                                         frame->data[1], frame->linesize[1],
                                         frame->data[2], frame->linesize[2],
                                         frame->width, frame->height);
                            }
                        }
                    }
                } else if (audioCallback && monoAudioBuf) {
                    // Lazy-lock VRD-MC3 audio stream if its first PES packet arrived after initial probe!
                    if (aDecCtx == NULL && pkt->stream_index >= 0 && pkt->stream_index < (int)fmtCtx->nb_streams) {
                        AVStream *cand = fmtCtx->streams[pkt->stream_index];
                        if (cand->codecpar && cand->codecpar->codec_type == AVMEDIA_TYPE_AUDIO) {
                            aDecCtx = openAudioDecoderForStream(cand, &aCodecName);
                            if (aDecCtx) {
                                aIdx = pkt->stream_index;
                                if (statusCallback) {
                                    statusCallback([NSString stringWithFormat:@"LIVE — 720x480i MPEG-2 + %@ AUDIO!", aCodecName]);
                                }
                            }
                        }
                    }
                    if (aDecCtx && pkt->stream_index == aIdx) {
                        if (avcodec_send_packet(aDecCtx, pkt) == 0) {
                            while (avcodec_receive_frame(aDecCtx, aFrame) == 0) {
                                int cnt = extractMonoFloatFromAVFrame(aFrame, monoAudioBuf, kMaxAudioSamples, &envState);
                                if (cnt > 0) {
                                    int sr = (aFrame->sample_rate > 1000) ? aFrame->sample_rate : 48000;
                                    audioCallback(monoAudioBuf, cnt, sr, aCodecName);
                                }
                            }
                        }
                    }
                }
                av_packet_unref(pkt);
            }

            av_frame_free(&aFrame);
            av_frame_free(&frame);
            av_packet_free(&pkt);
            if (aDecCtx) avcodec_free_context(&aDecCtx);
            avcodec_free_context(&decCtx);
            avformat_close_input(&fmtCtx);
        }
        if (monoAudioBuf) free(monoAudioBuf);
#else
        if (statusCallback) statusCallback(@"Demo Mode (link FFmpegKit Libavcodec for live UDP MPEG-2)");
#endif
    });
}

@end
