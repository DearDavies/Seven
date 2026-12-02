#include "ScrollRegistrationCore.h"
#include <stdlib.h>
#include <string.h>
#include <math.h>
#include <float.h>

typedef struct { int offset, valid, bad; float score; } Candidate;
static int compare(const void *a, const void *b) {
    const Candidate *x=a,*y=b;
    if(x->score!=y->score) return x->score<y->score?-1:1;
    /* Original tie order is unknown. Prefer smaller absolute motion deterministically. */
    if(abs(x->offset)!=abs(y->offset))return abs(x->offset)<abs(y->offset)?-1:1;
    return (x->offset>y->offset)-(x->offset<y->offset);
}
/* Horizontal INTER_AREA equivalent: vertical dimension is deliberately unchanged. */
static void area(const uint8_t *src,uint8_t *dst,int sw,int dw,int h) {
    if(sw==dw){memcpy(dst,src,(size_t)sw*h);return;}
    /* Integer area weights are exact and shared by every row. */
    for (int y = 0; y < h; y++) {
        const uint8_t *row = src + (size_t)y * sw;
        uint8_t *output = dst + (size_t)y * dw;
        for (int x = 0, left = 0; x < dw; x++, left += sw) {
            int right = left + sw;
            int first = left / dw;
            int last = (right - 1) / dw;
            int sum = row[first] * ((first + 1) * dw - left);
            for (int sx = first + 1; sx < last; sx++) sum += row[sx] * dw;
            sum += row[last] * (right - last * dw);
            int whole = sum / sw;
            int twice_remainder = 2 * (sum % sw);
            output[x] = (uint8_t)(whole + (twice_remainder > sw || (twice_remainder == sw && whole % 2)));
        }
    }
}
/* INTER_LINEAR on the ROI. Same coordinate centres as OpenCV; 8-bit rounding can differ by 1. */
static void linear(const uint8_t *src,uint8_t *dst,int sw,int dw,int h,int mask) {
    for(int y=0;y<h;y++)for(int x=0;x<dw;x++){
        double sx=((double)x+0.5)*sw/dw-0.5;
        if(sx<0)sx=0;if(sx>sw-1)sx=sw-1;
        int lo=(int)sx,hi=lo+1<sw?lo+1:lo;
        double fraction=sx-lo;
        int value=(int)lrint(src[(size_t)y*sw+lo]*(1-fraction)+src[(size_t)y*sw+hi]*fraction);
        dst[(size_t)y*dw+x]=mask?(value>10?255:0):(uint8_t)value;
    }
}
/* A shorter overlap needs more independent evidence than a normal match. Score
 * only columns away from the scrollbar and count rows with actual agreement. */
static Candidate score_short_overlap(const uint8_t *a, const uint8_t *b, const uint8_t *mask,
                                     int w, int h, int offset, int columns, int row_step, int minimum_rows) {
    Candidate candidate = {.offset = offset, .score = FLT_MAX};
    int supported_rows = 0;
    int inset = w / 32;
    int column_step = (w - 2 * inset + columns - 1) / columns;
    int start = offset < 0 ? -offset : 0;
    int end = offset > 0 ? h - offset : h;
    for (int y = start; y < end; y += row_step) {
        size_t old_row = (size_t)y * w, new_row = (size_t)(y + offset) * w;
        int agreeing = 0;
        for (int x = inset; x < w - inset; x += column_step) {
            size_t i = old_row + x, j = new_row + x;
            if (!(mask[i] | mask[j])) continue;
            candidate.valid++;
            if (abs((int)a[i] - (int)b[j]) > 10) candidate.bad++;
            else agreeing++;
        }
        supported_rows += agreeing >= 3;
    }
    if (supported_rows >= minimum_rows && candidate.valid >= 24)
        candidate.score = (float)candidate.bad / (float)candidate.valid;
    return candidate;
}

static void match_short_overlap(const uint8_t *a, const uint8_t *b, const uint8_t *mask,
                                int width, int height, Candidate *candidates, SevenScrollMatch *result) {
    int min_overlap = (height + 9) / 10;
    if (min_overlap < 12) min_overlap = 12;
    int maximum = height - min_overlap;
    if (maximum <= height / 2 || width < 12) return;
    int count = 0;
    for (int offset = -maximum; offset <= maximum; offset++) {
        if (!offset) continue;
        candidates[count++] = score_short_overlap(a, b, mask, width, height, offset, 24, 3, 3);
    }
    qsort(candidates, count, sizeof(Candidate), compare);
    int finalists = count < 16 ? count : 16;
    for (int i = 0; i < finalists; i++)
        candidates[i] = score_short_overlap(a, b, mask, width, height, candidates[i].offset, 128, 1, 6);
    qsort(candidates, finalists, sizeof(Candidate), compare);
    Candidate best = candidates[0];
    if (best.score >= 0.18f || candidates[1].score - best.score < 0.025f) return;

    result->status = 1;
    result->offset = best.offset;
    result->score = best.score;
    result->valid_pixels = best.valid;
    result->bad_pixels = best.bad;
    result->candidates += count;
    result->history[result->stages++] = (SevenScrollStage){24, count, finalists, best.offset, best.score, candidates[finalists - 1].score};
}

/* Unique translated rows provide a cheap proposal on stable pages. The
 * pixel verifier checks the resulting seam. */
typedef struct { uint64_t hash; int index; } RowFingerprint;

static int compare_fingerprints(const void *a, const void *b) {
    uint64_t first = ((const RowFingerprint *)a)->hash, second = ((const RowFingerprint *)b)->hash;
    return (first > second) - (first < second);
}

static void fingerprint_rows(const uint8_t *pixels, RowFingerprint *rows, int width, int height) {
    int inset = width / 32;
    int step = (width - 2 * inset + 31) / 32;
    for (int y = 0; y < height; y++) {
        const uint8_t *row = pixels + (size_t)y * width;
        int low = 255, high = 0;
        uint64_t hash = 14695981039346656037ull;
        for (int x = inset; x < width - inset; x += step) {
            if (row[x] < low) low = row[x];
            if (row[x] > high) high = row[x];
            hash = (hash ^ row[x]) * 1099511628211ull;
        }
        rows[y] = (RowFingerprint){high - low > 10 ? hash : 0, y};
    }
    qsort(rows, height, sizeof(RowFingerprint), compare_fingerprints);
}

static int match_stable_rows(const uint8_t *a, const uint8_t *b, const uint8_t *mask,
                             int width, int height, SevenScrollMatch *result) {
    int maximum = height - 4;
    if (width < 12 || maximum < 1) return 0;
    RowFingerprint *rows = malloc(2 * (size_t)height * sizeof(RowFingerprint));
    int *votes = calloc((size_t)maximum * 2 + 1, sizeof(int));
    if (!rows || !votes) { free(rows); free(votes); return 0; }
    RowFingerprint *next = rows + height;
    fingerprint_rows(a, rows, width, height);
    fingerprint_rows(b, next, width, height);

    // A repeated rule or blank line cannot vote for a displacement.
    for (int i = 0, j = 0; i < height && j < height;) {
        if (rows[i].hash < next[j].hash) { i++; continue; }
        if (next[j].hash < rows[i].hash) { j++; continue; }
        uint64_t hash = rows[i].hash;
        int old_start = i, next_start = j;
        while (i < height && rows[i].hash == hash) i++;
        while (j < height && next[j].hash == hash) j++;
        if (!hash || i - old_start != 1 || j - next_start != 1) continue;
        int offset = next[next_start].index - rows[old_start].index;
        if (offset && abs(offset) <= maximum) votes[offset + maximum]++;
    }

    int best = 0, runner_up = 0, proposed = 0, candidates = 0;
    for (int offset = -maximum; offset <= maximum; offset++) {
        int agreement = votes[offset + maximum];
        if (agreement) candidates++;
        if (agreement > best) {
            runner_up = best;
            best = agreement;
            proposed = offset;
        } else if (agreement > runner_up) {
            runner_up = agreement;
        }
    }
    free(rows);
    free(votes);
    if (best < 3 || best - runner_up < 3 || runner_up * 5 > best * 4) return 0;

    Candidate verified = score_short_overlap(a, b, mask, width, height, proposed, 128, 1, 3);
    if (verified.score > 0.025f) return 0;
    result->status = 1;
    result->offset = proposed;
    result->score = verified.score;
    result->valid_pixels = verified.valid;
    result->bad_pixels = verified.bad;
    result->candidates = candidates;
    result->feature_rows = best;
    return 1;
}

void seven_scroll_grayscale(const uint8_t *rgba, uint8_t *gray, int width, int target_width, int height) {
    for (int y = 0; y < height; y++) {
        uint8_t row[width];
        for (int x = 0; x < width; x++, rgba += 4)
            row[x] = (uint8_t)((299 * rgba[0] + 587 * rgba[1] + 114 * rgba[2] + 500) / 1000);
        area(row, gray + (size_t)y * target_width, width, target_width, 1);
    }
}

static SevenScrollMatch match(const uint8_t *old,const uint8_t *next,int width,int height,int allow_short_overlap){

    SevenScrollMatch result={.status=3,.score=FLT_MAX};
    if(!old||!next||width<1||height<2)return result;
    const int w=width>512?512:width;
    size_t count=(size_t)w*height;
    uint8_t *a=malloc(count),*b=malloc(count),*mask=calloc(count,1);
    uint8_t *ra=NULL,*rb=NULL,*rm=NULL,*sa=NULL,*sb=NULL,*sm=NULL;
    Candidate *candidates=NULL;
    if(!a||!b||!mask)goto cleanup;
    area(old,a,width,w,height);area(next,b,width,w,height);
    int x0=w,y0=height,x1=-1,y1=-1;
    for(int y=0;y<height;y++)for(int x=0;x<w;x++){
        size_t i=(size_t)y*w+x;
        if(abs((int)a[i]-(int)b[i])>10){mask[i]=255;if(x<x0)x0=x;if(x>x1)x1=x;if(y<y0)y0=y;if(y>y1)y1=y;}
    }
    int rw=x1>=x0?x1-x0+1:0,rh=y1>=y0?y1-y0+1:0;
    result.roi_x=x0;result.roi_y=y0;result.roi_width=rw;result.roi_height=rh;
    int small_change = (double)rw * rh < (double)w * height * 0.3;
    if (small_change && (!allow_short_overlap || rh < 12 || rw < 12)) {
        result.status = 0; result.score = 0; goto cleanup;
    }
    if(rh<2){result.status=2;goto cleanup;}
    size_t roi=(size_t)rw*rh;
    ra=malloc(roi);rb=malloc(roi);rm=malloc(roi);
    if(!ra||!rb||!rm)goto cleanup;
    for(int y=0;y<rh;y++){
        memcpy(ra+(size_t)y*rw,a+(size_t)(y+y0)*w+x0,rw);
        memcpy(rb+(size_t)y*rw,b+(size_t)(y+y0)*w+x0,rw);
        memcpy(rm+(size_t)y*rw,mask+(size_t)(y+y0)*w+x0,rw);
    }
    if (allow_short_overlap && match_stable_rows(ra, rb, rm, rw, rh, &result)) goto cleanup;
    if (small_change) {result.status=0;result.score=0;goto cleanup;}
    sa=malloc(roi);sb=malloc(roi);sm=malloc(roi);
    candidates=malloc((size_t)(allow_short_overlap ? 2*rh : rh+1)*sizeof(Candidate));
    if(!sa||!sb||!sm||!candidates)goto cleanup;
    int n=0;
    for(int d=-(rh/2);d<=rh/2;d++)if(d)candidates[n++]=(Candidate){.offset=d,.score=FLT_MAX};
    result.candidates=n;
    int stage=rw/32;if(stage<1)stage=1;
    for(;;){
        linear(ra,sa,rw,stage,rh,0);linear(rb,sb,rw,stage,rh,0);linear(rm,sm,rw,stage,rh,1);
        int row_step = stage < rw / 4 && rh >= 320 ? (rh + 159) / 160 : 1;
        for(int i=0;i<n;i++){
            int d=candidates[i].offset,start=d<0?-d:0,rows=rh-abs(d),valid=0,bad=0;
            for(int y=0;y<rows;y+=row_step){
                size_t ia=(size_t)(start+y)*stage,ib=(size_t)(start+y+d)*stage;
                for(int x=0;x<stage;x++)if(sm[ia+x]|sm[ib+x]){
                    valid++;if(abs((int)sa[ia+x]-(int)sb[ib+x])>10)bad++;
                }
            }
            candidates[i].valid=valid;candidates[i].bad=bad;
            candidates[i].score=valid?(float)bad/(float)valid:FLT_MAX;
        }
        qsort(candidates,n,sizeof(Candidate),compare);
        int survivors=n/2;if(survivors<1)survivors=1;
        result.history[result.stages]=(SevenScrollStage){stage,n,survivors,candidates[0].offset,candidates[0].score,candidates[survivors-1].score};
        result.stages++;result.offset=candidates[0].offset;result.score=candidates[0].score;
        result.valid_pixels=candidates[0].valid;result.bad_pixels=candidates[0].bad;
        n=survivors;
        if(stage==rw)break;
        stage=stage*2<rw?stage*2:rw;
    }
    result.status=result.score<0.3f?1:2;
    if (allow_short_overlap && result.status == 2)
        match_short_overlap(ra, rb, rm, rw, rh, candidates, &result);
cleanup:
    free(a);free(b);free(mask);free(ra);free(rb);free(rm);free(sa);free(sb);free(sm);free(candidates);
    return result;
}

SevenScrollMatch seven_scroll_match(const uint8_t *old, const uint8_t *next, int width, int height) {
    return match(old, next, width, height, 0);
}

SevenScrollMatch seven_scroll_match_viewport(const uint8_t *old, const uint8_t *next, int width, int height) {
    return match(old, next, width, height, 1);
}

void seven_scroll_reduce(const uint8_t *source,uint8_t *destination,int width,int target_width,int height) {
    if(source && destination && width>0 && target_width>0 && target_width<=width && height>0)
        area(source,destination,width,target_width,height);
}
