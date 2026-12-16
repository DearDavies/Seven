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

static const uint64_t fingerprint_seed = 14695981039346656037ull;
static const uint64_t fingerprint_prime = 1099511628211ull;

static uint64_t exact_fingerprint(const uint8_t *row, int width) {
    int step = (width + 31) / 32;
    int low = 255, high = 0;
    uint64_t hash = fingerprint_seed;
    for (int x = 0; x < width; x += step) {
        if (row[x] < low) low = row[x];
        if (row[x] > high) high = row[x];
        hash = (hash ^ row[x]) * fingerprint_prime;
    }
    return high - low > 10 ? hash : 0;
}

static uint64_t gradient_fingerprint(const uint8_t *row, int width) {
    // Pair adjacent pixels and hash their local contrast. Uniform tone shifts
    // and small changes in antialiasing have little effect on these edges.
    int previous = row[0] + row[1], edges = 0;
    uint64_t hash = fingerprint_seed;
    for (int x = 2; x + 1 < width; x += 2) {
        int sum = row[x] + row[x + 1];
        int delta = sum - previous;
        int magnitude = abs(delta) / 32;
        unsigned symbol = magnitude ? (unsigned)(2 * magnitude + (delta > 0)) : 0;
        hash = (hash ^ symbol) * fingerprint_prime;
        edges += magnitude != 0;
        previous = sum;
    }
    return edges >= 2 ? hash : 0;
}

static int fingerprint_rows(const uint8_t *pixels, RowFingerprint *rows, int stride, int left, int width, int height, int gradients) {
    int count = 0, inset = width / 32;
    for (int y = 0; y < height; y++) {
        const uint8_t *row = pixels + (size_t)y * stride + left + inset;
        int columns = width - 2 * inset;
        uint64_t hash = gradients ? gradient_fingerprint(row, columns) : exact_fingerprint(row, columns);
        if (hash) rows[count++] = (RowFingerprint){hash, y};
    }
    qsort(rows, count, sizeof(RowFingerprint), compare_fingerprints);
    return count;
}

static void vote_unique_rows(const RowFingerprint *rows, int old_count, const RowFingerprint *next, int new_count,
                             int maximum, int *votes) {
    // Repeated rules cannot vote for a displacement.
    for (int i = 0, j = 0; i < old_count && j < new_count;) {
        if (rows[i].hash < next[j].hash) { i++; continue; }
        if (next[j].hash < rows[i].hash) { j++; continue; }
        uint64_t hash = rows[i].hash;
        int old_start = i, next_start = j;
        while (i < old_count && rows[i].hash == hash) i++;
        while (j < new_count && next[j].hash == hash) j++;
        if (i - old_start != 1 || j - next_start != 1) continue;
        int offset = next[next_start].index - rows[old_start].index;
        if (offset && abs(offset) <= maximum) votes[offset + maximum]++;
    }
}

static int match_stable_rows(const uint8_t *a, const uint8_t *b, const uint8_t *mask,
                             int width, int height, SevenScrollMatch *result) {
    int maximum = height - 4;
    if (width < 12 || maximum < 1) return 0;
    RowFingerprint *rows = malloc(2 * (size_t)height * sizeof(RowFingerprint));
    int *votes = calloc((size_t)maximum * 2 + 1, sizeof(int));
    if (!rows || !votes) { free(rows); free(votes); return 0; }
    RowFingerprint *next = rows + height;
    int old_count = fingerprint_rows(a, rows, width, 0, width, height, 0);
    int new_count = fingerprint_rows(b, next, width, 0, width, height, 0);
    vote_unique_rows(rows, old_count, next, new_count, maximum, votes);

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

/* Timelines can have several unrelated changes in one viewport. Vote on
 * separate horizontal regions so a video or side panel cannot erase evidence
 * from nearby text. Verify the translation against pixels within those regions. */
static int match_local_rows(const uint8_t *a, const uint8_t *b, const uint8_t *mask,
                            int width, int height, int preferred, SevenScrollMatch *result) {
    if (width < 48 || height < 32) return 0;
    int minimum_overlap = height / 12 > 20 ? height / 12 : 20;
    int maximum = height - minimum_overlap;
    int count = 2 * maximum + 1;
    int band_width = width / 4 < 32 ? width / 4 : 32;
    int band_step = band_width / 2;
    int edge = width / 32;
    RowFingerprint *rows = malloc(2 * (size_t)height * sizeof(*rows));
    int *votes = calloc((size_t)count, sizeof(*votes));
    if (!rows || !votes) { free(rows); free(votes); return 0; }
    RowFingerprint *next = rows + height;
    for (int x = edge; x + band_width <= width - edge; x += band_step) {
        int old_count = fingerprint_rows(a, rows, width, x, band_width, height, 1);
        int new_count = fingerprint_rows(b, next, width, x, band_width, height, 1);
        vote_unique_rows(rows, old_count, next, new_count, maximum, votes);
    }

    int best = 0, second = 0, offset = 0, candidates = 0;
    for (int i = 0; i < count; i++) {
        int support = votes[i];
        if (support) candidates++;
        if (support > best) {
            second = best;
            best = support;
            offset = i - maximum;
        } else if (support > second) {
            second = support;
        }
    }
    free(rows);
    free(votes);
    if (best < 10 || best - second < 6 || second * 4 > best * 3) return 0;

    int start = offset < 0 ? -offset : 0;
    int end = offset > 0 ? height - offset : height;
    int first = -1, last = -1, seam = -1, supported = 0, verified = 0, rejected = 0;
    int leftmost = width, rightmost = 0;
    for (int y = start; y < end; y++) {
        size_t old_row = (size_t)y * width, new_row = (size_t)(y + offset) * width;
        int row_supported = 0;
        for (int x = edge; x + band_width <= width - edge; x += band_step) {
            int low = 255, high = 0, changed = 0, bad = 0;
            for (int column = x; column < x + band_width; column++) {
                size_t i = old_row + column, j = new_row + column;
                int value = a[i];
                if (value < low) low = value;
                if (value > high) high = value;
                changed += (mask[i] | mask[j]) != 0;
                bad += abs(value - b[j]) > 10;
            }
            if (changed < 4 || high - low < 20 || bad * 8 > band_width) continue;
            verified += band_width;
            rejected += bad;
            row_supported = 1;
            if (x < leftmost) leftmost = x;
            if (x + band_width > rightmost) rightmost = x + band_width;
        }
        if (!row_supported) continue;
        int target_row = y + offset;
        if (first < 0) first = target_row;
        last = target_row;
        supported++;
        if (seam < 0 || abs(target_row - preferred) < abs(seam - preferred)) seam = target_row;
    }
    int overlap = end - start;
    int required_span = overlap / 3 < 24 ? overlap / 3 : 24;
    if (supported < 8 || last - first < required_span || rightmost - leftmost < width / 12) return 0;

    result->status = 1;
    result->offset = offset;
    result->score = (float)rejected / (float)verified;
    result->valid_pixels = verified;
    result->bad_pixels = rejected;
    result->candidates = candidates;
    result->feature_rows = supported;
    result->verified_seam = result->roi_y + seam + 1;
    return 1;
}

/* Fractional browser scrolling can rasterize the same edge between two
 * rows. Normalize either viewport to a nearby sampling phase, then use the
 * same local evidence and pixel verification as for an integer translation. */
static int match_fractional_rows(const uint8_t *a, const uint8_t *b, const uint8_t *mask,
                                 int width, int height, int preferred, SevenScrollMatch *result) {
    if (width < 48 || height < 32) return 0;
    uint8_t *normalized = malloc((size_t)width * height);
    if (!normalized) return 0;
    SevenScrollMatch best = {0};
    int ambiguous = 0;
    for (int input = 0; input < 2; input++) {
        const uint8_t *source = input == 0 ? a : b;
        for (int direction = -1; direction <= 1; direction += 2) {
            for (int y = 0; y < height; y++) {
                int other = y + direction;
                if (other < 0 || other >= height) other = y;
                size_t index = (size_t)y * width, neighbor = (size_t)other * width;
                for (int x = 0; x < width; x++)
                    normalized[index + x] = (uint8_t)((3 * source[index + x] + source[neighbor + x] + 2) / 4);
            }
            SevenScrollMatch trial = *result;
            if (!match_local_rows(input == 0 ? normalized : a, input == 1 ? normalized : b,
                                  mask, width, height, preferred, &trial)) continue;
            if (best.status == 1 && best.offset != trial.offset) { ambiguous = 1; break; }
            if (best.status != 1 || trial.feature_rows > best.feature_rows) best = trial;
        }
        if (ambiguous) break;
    }
    free(normalized);
    if (ambiguous || best.status != 1) return 0;
    *result = best;
    return 1;
}

void seven_scroll_grayscale_strided(const uint8_t *pixels, size_t bytes_per_row, int width, int target_width, int height,
                                    int red, int green, int blue, uint8_t *gray) {
    if (!pixels || !gray || width <= 0 || target_width <= 0 || target_width > width || height <= 0) return;
    if (bytes_per_row < (size_t)width * 4 || red < 0 || red > 3 || green < 0 || green > 3 || blue < 0 || blue > 3) return;
    for (int y = 0; y < height; y++) {
        const uint8_t *pixel = pixels + (size_t)y * bytes_per_row;
        uint8_t row[width];
        for (int x = 0; x < width; x++, pixel += 4)
            row[x] = (uint8_t)((299 * pixel[red] + 587 * pixel[green] + 114 * pixel[blue] + 500) / 1000);
        area(row, gray + (size_t)y * target_width, width, target_width, 1);
    }
}

void seven_scroll_grayscale(const uint8_t *rgba, uint8_t *gray, int width, int target_width, int height) {
    if (width <= 0) return;
    seven_scroll_grayscale_strided(rgba, (size_t)width * 4, width, target_width, height, 0, 1, 2, gray);
}

int seven_scroll_pixels_equal(const uint8_t *a, size_t a_bytes_per_row, const uint8_t *b, size_t b_bytes_per_row,
                              int width, int height, int compare_fourth) {
    if (!a || !b || width <= 0 || height <= 0) return 0;
    size_t row_bytes = (size_t)width * 4;
    if (a_bytes_per_row < row_bytes || b_bytes_per_row < row_bytes) return 0;
    for (int y = 0; y < height; y++) {
        const uint8_t *left = a + (size_t)y * a_bytes_per_row, *right = b + (size_t)y * b_bytes_per_row;
        if (compare_fourth) {
            if (memcmp(left, right, row_bytes) != 0) return 0;
            continue;
        }
        for (int x = 0; x < width; x++, left += 4, right += 4)
            if (left[0] != right[0] || left[1] != right[1] || left[2] != right[2]) return 0;
    }
    return 1;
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
    if (allow_short_overlap &&
        (match_stable_rows(ra, rb, rm, rw, rh, &result) ||
         match_local_rows(ra, rb, rm, rw, rh, height / 2 - y0, &result) ||
         match_fractional_rows(ra, rb, rm, rw, rh, height / 2 - y0, &result))) goto cleanup;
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
