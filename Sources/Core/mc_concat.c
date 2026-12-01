#include "mc_core.h"
#include <libavformat/avformat.h>
#include <stdio.h>
#include <string.h>

/* Joins recordings with the same streams into one file without re-encoding (a crash split a recording into
   parts). Each part continues where the previous one ended: the time in between (the crash) is left out.
   Returns 0, or -1 with a message in err. */
int mc_concat_files(const char *const *inputs, int n, const char *output, char *err, int errlen) {
    AVFormatContext *out = NULL;
    AVFormatContext *first = NULL;
    int ret = -1;
    err[0] = 0;
    if (n < 1) { snprintf(err, errlen, "no input"); return -1; }
    if (avformat_open_input(&first, inputs[0], NULL, NULL) < 0 || avformat_find_stream_info(first, NULL) < 0) {
        snprintf(err, errlen, "cannot open %s", inputs[0]); goto done;
    }
    if (avformat_alloc_output_context2(&out, NULL, NULL, output) < 0 || !out) { snprintf(err, errlen, "no muxer for %s", output); goto done; }
    for (unsigned i = 0; i < first->nb_streams; i++) {
        AVStream *s = avformat_new_stream(out, NULL);
        if (!s || avcodec_parameters_copy(s->codecpar, first->streams[i]->codecpar) < 0) { snprintf(err, errlen, "stream copy"); goto done; }
        s->codecpar->codec_tag = 0;
        s->time_base = first->streams[i]->time_base;
    }
    if (!(out->oformat->flags & AVFMT_NOFILE) && avio_open(&out->pb, output, AVIO_FLAG_WRITE) < 0) { snprintf(err, errlen, "cannot write %s", output); goto done; }
    if (avformat_write_header(out, NULL) < 0) { snprintf(err, errlen, "write header"); goto done; }

    int64_t offset_us = 0;                      /* where the current part starts on the joined timeline */
    for (int k = 0; k < n; k++) {
        AVFormatContext *in = NULL;
        if (k == 0) { in = first; first = NULL; }
        else if (avformat_open_input(&in, inputs[k], NULL, NULL) < 0 || avformat_find_stream_info(in, NULL) < 0) {
            snprintf(err, errlen, "cannot open %s", inputs[k]); avformat_close_input(&in); goto trailer;
        }
        if (in->nb_streams != out->nb_streams) { snprintf(err, errlen, "%s: other streams", inputs[k]); avformat_close_input(&in); goto trailer; }
        for (unsigned i = 0; i < in->nb_streams; i++) {
            AVCodecParameters *a = in->streams[i]->codecpar, *b = out->streams[i]->codecpar;
            if (a->codec_id != b->codec_id || a->width != b->width || a->height != b->height || a->sample_rate != b->sample_rate) {
                snprintf(err, errlen, "%s: stream %u differs", inputs[k], i); avformat_close_input(&in); goto trailer;
            }
        }
        int64_t start_us = INT64_MAX, end_us = 0;
        for (unsigned i = 0; i < in->nb_streams; i++) {      /* this part's own start (first packet) */
            AVStream *s = in->streams[i];
            if (s->start_time != AV_NOPTS_VALUE) {
                int64_t t = av_rescale_q(s->start_time, s->time_base, AV_TIME_BASE_Q);
                if (t < start_us) start_us = t;
            }
        }
        if (start_us == INT64_MAX) start_us = 0;
        AVPacket *p = av_packet_alloc();
        while (p && av_read_frame(in, p) >= 0) {
            AVStream *is = in->streams[p->stream_index], *os = out->streams[p->stream_index];
            int64_t shift = av_rescale_q(offset_us - start_us, AV_TIME_BASE_Q, is->time_base);
            if (p->pts != AV_NOPTS_VALUE) p->pts += shift;
            if (p->dts != AV_NOPTS_VALUE) p->dts += shift;
            int64_t ts = p->pts != AV_NOPTS_VALUE ? p->pts : p->dts;
            if (ts != AV_NOPTS_VALUE) {
                int64_t e = av_rescale_q(ts + (p->duration > 0 ? p->duration : 0), is->time_base, AV_TIME_BASE_Q);
                if (e > end_us) end_us = e;
            }
            av_packet_rescale_ts(p, is->time_base, os->time_base);
            p->pos = -1;
            if (av_interleaved_write_frame(out, p) < 0) { snprintf(err, errlen, "write failed"); av_packet_free(&p); avformat_close_input(&in); goto trailer; }
        }
        av_packet_free(&p);
        avformat_close_input(&in);
        offset_us = end_us > offset_us ? end_us : offset_us;
    }
    ret = 0;
trailer:
    av_write_trailer(out);
done:
    if (first) avformat_close_input(&first);
    if (out) {
        if (out->pb && !(out->oformat->flags & AVFMT_NOFILE)) avio_closep(&out->pb);
        avformat_free_context(out);
    }
    return ret;
}
