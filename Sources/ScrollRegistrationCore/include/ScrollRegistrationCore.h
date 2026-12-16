#ifndef SEVEN_SCROLL_REGISTRATION_H
#define SEVEN_SCROLL_REGISTRATION_H
#include <stddef.h>
#include <stdint.h>
typedef struct {
    int width, candidates, survivors, best_offset;
    float best_score, cutoff_score;
} SevenScrollStage;
typedef struct {
    int status; /* 0 small change, 1 matched, 2 rejected, 3 allocation failure */
    int offset, roi_x, roi_y, roi_width, roi_height;
    int candidates, stages, valid_pixels, bad_pixels, feature_rows;
    int verified_seam; /* New viewport row plus one, or zero when not set. */
    float score;
    SevenScrollStage history[10]; /* <=7 stages for a <=512-wide ROI */
} SevenScrollMatch;
/* Match grayscale frames and report the vertical offset and match quality. */
SevenScrollMatch seven_scroll_match(const uint8_t *old_gray, const uint8_t *new_gray, int width, int height);
/* Full-height viewport registration can verify a shorter overlap on a normal match failure. */
SevenScrollMatch seven_scroll_match_viewport(const uint8_t *old_gray, const uint8_t *new_gray, int width, int height);
/* Convert RGBA without upscaling. Invalid inputs leave the destination unchanged. */
void seven_scroll_grayscale(const uint8_t *rgba, uint8_t *gray, int width, int target_width, int height);
/* The same conversion for 4-byte pixels at any row stride, with the red, green and blue bytes at the given offsets. */
void seven_scroll_grayscale_strided(const uint8_t *pixels, size_t bytes_per_row, int width, int target_width, int height,
                                    int red, int green, int blue, uint8_t *gray);
/* Whether two images of 4-byte pixels match; with compare_fourth zero the fourth byte of each pixel is ignored. */
int seven_scroll_pixels_equal(const uint8_t *a, size_t a_bytes_per_row, const uint8_t *b, size_t b_bytes_per_row,
                              int width, int height, int compare_fourth);
/* Bounded grayscale reference snapshots; same area reduction as the matcher. */
void seven_scroll_reduce(const uint8_t *source, uint8_t *destination, int width, int target_width, int height);
#endif
