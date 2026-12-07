#include "StressMatrix.h"

#include <arm_neon.h>
#include <stddef.h>
#include <stdlib.h>

enum { tile_rows = 4, vector_width = 4, tile_vectors = 4, tile_columns = vector_width * tile_vectors };

struct StressMatrix {
    float left[stress_matrix_side][stress_matrix_side];
    float right_tiles[stress_matrix_side / tile_columns][stress_matrix_side][tile_columns];
    uint32_t batch;
};

static float next_input(uint32_t *state) {
    *state = *state * 1664525u + 1013904223u;
    return (float)((*state >> 24) + 1u) * (1.0f / 256.0f);
}

StressMatrix *stress_matrix_create(uint32_t seed) {
    StressMatrix *matrix = malloc(sizeof(*matrix));
    if (!matrix) {
        return NULL;
    }

    matrix->batch = 0;
    for (size_t row = 0; row < stress_matrix_side; row++) {
        for (size_t column = 0; column < stress_matrix_side; column++) {
            matrix->left[row][column] = next_input(&seed);
            matrix->right_tiles[column / tile_columns][row][column % tile_columns] = next_input(&seed);
        }
    }
    return matrix;
}

uint32_t stress_matrix_run(StressMatrix *matrix) {
    uint32_t batch = matrix->batch++;
    size_t row_to_change = batch % stress_matrix_side;
    matrix->left[row_to_change][0] = (float)(((batch / stress_matrix_side) & 255u) + 1u) * (1.0f / 256.0f);
    uint32x4_t checksum = vdupq_n_u32(2166136261u);

    // Keep independent vector accumulators in registers and reuse each right-hand load across four rows.
    for (size_t row = 0; row < stress_matrix_side; row += tile_rows) {
        for (size_t tile = 0; tile < stress_matrix_side / tile_columns; tile++) {
            float32x4_t sums[tile_rows][tile_vectors] = {0};
            for (size_t element = 0; element < stress_matrix_side; element++) {
                const float *right = matrix->right_tiles[tile][element];
                float32x4_t right_vectors[tile_vectors];
                #pragma clang loop unroll(full)
                for (size_t vector = 0; vector < tile_vectors; vector++) {
                    right_vectors[vector] = vld1q_f32(right + vector * vector_width);
                }
                #pragma clang loop unroll(full)
                for (size_t lane = 0; lane < tile_rows; lane++) {
                    float left = matrix->left[row + lane][element];
                    #pragma clang loop unroll(full)
                    for (size_t vector = 0; vector < tile_vectors; vector++) {
                        sums[lane][vector] = vfmaq_n_f32(sums[lane][vector], right_vectors[vector], left);
                    }
                }
            }
            for (size_t lane = 0; lane < tile_rows; lane++) {
                for (size_t vector = 0; vector < tile_vectors; vector++) {
                    checksum = veorq_u32(
                        vmulq_n_u32(checksum, 16777619u), vreinterpretq_u32_f32(sums[lane][vector])
                    );
                }
            }
        }
    }
    return vaddvq_u32(checksum);
}

void stress_matrix_destroy(StressMatrix *matrix) {
    free(matrix);
}
