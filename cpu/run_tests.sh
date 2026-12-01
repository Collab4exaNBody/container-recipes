#!/bin/bash
# Run the onika / exaNBody ctest suites inside a dev image (built with build_image.sh --dev).
#
#   ./run_tests.sh                          # exanb:cpu-gcc-dev, onika + exaNBody
#   ./run_tests.sh --compiler clang         # exanb:cpu-clang-dev
#   ./run_tests.sh --project exaNBody -R snap   # one project, extra args go to ctest
#   ./run_tests.sh --image my:tag ...
#
# Notes:
#   - --shm-size: MPI uses shared memory between ranks, podman's default /dev/shm (64 MB)
#     is too small for the multi-rank tests.
#   - egl tests are excluded: EGLRender is not part of the image.
#   - OMP_TOOL_LIBRARIES: with clang/libomp, onika's OMPT tool (task profiling) is only found
#     when named explicitly, otherwise profiling-enabled runs crash. Ignored by GCC's libgomp.
#   - same exclusions as onika's CI for the long OpenMP task / many-rank tests.
set -e

COMPILER=gcc
IMAGE=
PROJECTS="onika exaNBody"
CTEST_ARGS=()

while [ $# -gt 0 ]; do
  case "$1" in
    --compiler) COMPILER=$2 ; shift ;;
    --image)    IMAGE=$2 ; shift ;;
    --project)  PROJECTS=$2 ; shift ;;
    *)          CTEST_ARGS+=("$1") ;;
  esac
  shift
done
IMAGE=${IMAGE:-exanb:cpu-${COMPILER}-dev}

EXCLUDE='egl|onika_test_omp_tasks_(5|6|7|8|9|10|11)$|(np[4-9](_|$)|np[0-9]{2,}(_|$))'

for p in ${PROJECTS}; do
  echo "===== ${p} (${IMAGE})"
  podman run --rm --shm-size=1g -e OMP_TOOL_LIBRARIES=/opt/onika/lib/libonika.so "${IMAGE}" bash -c \
    "cd /build/${p} && ctest --output-on-failure -E '${EXCLUDE}' ${CTEST_ARGS[*]}" || RC=1
done
exit ${RC:-0}
