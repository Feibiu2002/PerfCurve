#ifndef STRESS_MATRIX_H
#define STRESS_MATRIX_H

#include <stdint.h>

enum { stress_matrix_side = 512 };
typedef struct StressMatrix StressMatrix;

StressMatrix *stress_matrix_create(uint32_t seed);
uint32_t stress_matrix_run(StressMatrix *matrix);
void stress_matrix_destroy(StressMatrix *matrix);

#endif
