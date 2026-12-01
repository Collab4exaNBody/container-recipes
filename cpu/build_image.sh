#!/bin/bash
# Build the onika/exaNBody(/exaStamp) CPU image.
#
#   ./build_image.sh                  # GitHub main branches, GCC, with exaStamp -> exanb:cpu-gcc
#   ./build_image.sh --compiler clang # clang 18 + libomp (same as the "CMake CPU Clang" CI) -> exanb:cpu-clang
#   ./build_image.sh --local          # use local checkouts in $EXANBODY_ROOT
#   ./build_image.sh --no-exastamp    # onika + exaNBody only
#   ./build_image.sh --dev            # keep toolchain + build tree (target 'build') -> exanb:cpu-<compiler>-dev
#                                     # (needed by run_tests.sh)
#   ./build_image.sh -k               # exaStamp: keep building after errors (collect all of them)
#   ./build_image.sh -j 12 --native   # 12 jobs, -march=native (non-portable image)
#   ./build_image.sh --onika-ref hip-compilation --exanbody-ref hip-compilation
#                                     # branch/tag/SHA (resolved to a SHA, so new pushes are fetched)
#   extra args after '--' go straight to podman build, e.g. -- --no-cache
#
# Log the build:  ./build_image.sh ... 2>&1 | tee image_build.log
set -e

HERE=$(cd "$(dirname "$0")" && pwd)
EXANBODY_ROOT=${EXANBODY_ROOT:-$(cd "${HERE}/../.." && pwd)}

COMPILER=gcc
TAG=
DEV=
TARGET=runtime
SRC=git
BUILD_EXASTAMP=ON
BUILD_KEEP_GOING=OFF
NJOBS=$(( $(nproc) > 2 ? $(nproc) - 2 : 1 ))
ARCH_FLAGS="-march=x86-64-v3"
ONIKA_REF=main ; EXANBODY_REF=main ; EXASTAMP_REF=main
GH=https://github.com/Collab4exaNBody
EXTRA=()

while [ $# -gt 0 ]; do
  case "$1" in
    --compiler)     COMPILER=$2 ; shift ;;
    --local)        SRC=local ;;
    --no-exastamp)  BUILD_EXASTAMP=OFF ;;
    --dev)          TARGET=build ; DEV=-dev ;;
    --native)       ARCH_FLAGS="-march=native" ;;
    -k)             BUILD_KEEP_GOING=ON ;;
    --onika-ref)    ONIKA_REF=$2 ; shift ;;
    --exanbody-ref) EXANBODY_REF=$2 ; shift ;;
    --exastamp-ref) EXASTAMP_REF=$2 ; shift ;;
    -j)             NJOBS=$2 ; shift ;;
    -t|--tag)       TAG=$2 ; shift ;;
    --)             shift ; EXTRA=("$@") ; break ;;
    *) echo "unknown option $1" ; exit 1 ;;
  esac
  shift
done

case "${COMPILER}" in
  gcc|clang) ;;
  *) echo "--compiler must be gcc or clang" ; exit 1 ;;
esac
TAG=${TAG:-exanb:cpu-${COMPILER}${DEV}}

# resolve branch/tag -> commit SHA (a full 40-hex SHA is kept as is)
resolve() {
  if [[ "$2" =~ ^[0-9a-f]{40}$ ]]; then echo "$2" ; return ; fi
  local sha
  sha=$(git ls-remote "$1" "refs/heads/$2" "refs/tags/$2^{}" "refs/tags/$2" | head -1 | cut -f1)
  [ -n "${sha}" ] || { echo "cannot resolve '$2' in $1" >&2 ; exit 1 ; }
  echo "${sha}"
}
CTX=()
if [ "${SRC}" = "git" ]; then
  ONIKA_SHA=$(resolve ${GH}/onika.git ${ONIKA_REF})
  EXANBODY_SHA=$(resolve ${GH}/exaNBody.git ${EXANBODY_REF})
  EXASTAMP_SHA=$(resolve ${GH}/exaStamp.git ${EXASTAMP_REF})
  echo "onika    ${ONIKA_REF} -> ${ONIKA_SHA}"
  echo "exaNBody ${EXANBODY_REF} -> ${EXANBODY_SHA}"
  echo "exaStamp ${EXASTAMP_REF} -> ${EXASTAMP_SHA}"
  CTX=(--build-arg ONIKA_REF=${ONIKA_SHA}
       --build-arg EXANBODY_REF=${EXANBODY_SHA}
       --build-arg EXASTAMP_REF=${EXASTAMP_SHA}
       --label org.exanb.onika=${ONIKA_REF}@${ONIKA_SHA}
       --label org.exanb.exanbody=${EXANBODY_REF}@${EXANBODY_SHA}
       --label org.exanb.exastamp=${EXASTAMP_REF}@${EXASTAMP_SHA})
fi
if [ "${SRC}" = "local" ]; then
  XSP_DIR=${EXANBODY_ROOT}/exaStamp
  if [ "${BUILD_EXASTAMP}" = "OFF" ]; then
    XSP_DIR=$(mktemp -d) ; trap 'rmdir "${XSP_DIR}"' EXIT
  fi
  CTX=(--build-context onika=${EXANBODY_ROOT}/onika
       --build-context exanbody=${EXANBODY_ROOT}/exaNBody
       --build-context exastamp=${XSP_DIR})
fi

set -x
# --format docker: OCI format ignores the SHELL instruction (bash is needed for setup-env.sh)
podman build --format docker -t "${TAG}" --target "${TARGET}" \
  --build-arg SRC=${SRC} \
  --build-arg COMPILER=${COMPILER} \
  --build-arg BUILD_EXASTAMP=${BUILD_EXASTAMP} \
  --build-arg BUILD_KEEP_GOING=${BUILD_KEEP_GOING} \
  --build-arg NJOBS=${NJOBS} \
  --build-arg ARCH_FLAGS="${ARCH_FLAGS}" \
  --label org.exanb.compiler=${COMPILER} \
  "${CTX[@]}" "${EXTRA[@]}" \
  -f "${HERE}/Containerfile" "${HERE}"
