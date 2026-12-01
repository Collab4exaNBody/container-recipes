#!/bin/bash
# Build the onika/exaNBody(/exaStamp) GPU image, HIP (AMD) or CUDA (NVIDIA).
#
#   ./build_image.sh --backend hip      # ROCm 7.2.4, gfx90a (MI250X)       -> exanb:hip
#   ./build_image.sh --backend cuda     # CUDA 13.3.0, sm_80 (A100)          -> exanb:cuda
#   ./build_image.sh --backend hip --gpu-arch gfx942   # MI300
#   ./build_image.sh --backend cuda --gpu-arch 90      # H100 / GH200
#   ./build_image.sh --backend hip --rocm 7.1.1        # other ROCm version (repo.radeon.com/rocm/apt/)
#   ./build_image.sh --backend cuda --cuda 12.9.1      # other CUDA version (nvidia/cuda image tag)
#   ./build_image.sh --backend hip --no-hipfft         # skip hipFFT (exaStamp PPPM falls back to CPU FFT)
#   ./build_image.sh ... --local        # use local checkouts in $EXANBODY_ROOT
#   ./build_image.sh ... --no-exastamp  # onika + exaNBody only
#   ./build_image.sh ... --dev          # keep toolchain + build tree (target 'build') -> exanb:<backend>-dev
#   ./build_image.sh ... -k             # exaStamp: keep building after errors (collect all of them)
#   ./build_image.sh ... --onika-ref hip-compilation --exanbody-ref hip-compilation
#                                       # branch/tag/SHA (resolved to a SHA, so new pushes are fetched)
#   extra args after '--' go straight to podman build, e.g. -- --no-cache
#
# Compiling for a GPU architecture does not need that GPU (nor any GPU) on the build machine.
# Log the build:  ./build_image.sh ... 2>&1 | tee image_build.log
set -e

HERE=$(cd "$(dirname "$0")" && pwd)
# directory holding the onika/, exaNBody/ and exaStamp/ checkouts (for --local)
EXANBODY_ROOT=${EXANBODY_ROOT:-$(cd "${HERE}/../.." && pwd)}

BACKEND=
TAG=
DEV=
TARGET=runtime
SRC=git
BUILD_EXASTAMP=ON
BUILD_KEEP_GOING=OFF
NJOBS=$(( $(nproc) > 2 ? $(nproc) - 2 : 1 ))
ARCH_FLAGS="-march=x86-64-v3"
GPU_ARCH=
ROCM_VERSION=7.2.4
CUDA_VERSION=13.3.0
WITH_HIPFFT=ON
ONIKA_REF=main ; EXANBODY_REF=main ; EXASTAMP_REF=main
GH=https://github.com/Collab4exaNBody
EXTRA=()

while [ $# -gt 0 ]; do
  case "$1" in
    --backend)      BACKEND=$2 ; shift ;;
    --local)        SRC=local ;;
    --no-exastamp)  BUILD_EXASTAMP=OFF ;;
    --dev)          TARGET=build ; DEV=-dev ;;
    --native)       ARCH_FLAGS="-march=native" ;;
    -k)             BUILD_KEEP_GOING=ON ;;
    --gpu-arch)     GPU_ARCH=$2 ; shift ;;
    --rocm)         ROCM_VERSION=$2 ; shift ;;
    --cuda)         CUDA_VERSION=$2 ; shift ;;
    --no-hipfft)    WITH_HIPFFT=OFF ;;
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

BACKEND_ARGS=()
case "${BACKEND}" in
  hip)
    GPU_ARCH=${GPU_ARCH:-gfx90a}
    BACKEND_ARGS=(--build-arg ROCM_VERSION=${ROCM_VERSION}
                  --build-arg WITH_HIPFFT=${WITH_HIPFFT}
                  --label org.exanb.rocm=${ROCM_VERSION}) ;;
  cuda)
    GPU_ARCH=${GPU_ARCH:-80}
    BACKEND_ARGS=(--build-arg CUDA_VERSION=${CUDA_VERSION}
                  --label org.exanb.cuda=${CUDA_VERSION}) ;;
  *) echo "--backend must be hip or cuda" ; exit 1 ;;
esac
TAG=${TAG:-exanb:${BACKEND}${DEV}}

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
  --build-arg BUILD_EXASTAMP=${BUILD_EXASTAMP} \
  --build-arg BUILD_KEEP_GOING=${BUILD_KEEP_GOING} \
  --build-arg NJOBS=${NJOBS} \
  --build-arg ARCH_FLAGS="${ARCH_FLAGS}" \
  --build-arg GPU_ARCH="${GPU_ARCH}" \
  --label org.exanb.backend=${BACKEND} \
  --label org.exanb.gpu-arch="${GPU_ARCH}" \
  "${BACKEND_ARGS[@]}" "${CTX[@]}" "${EXTRA[@]}" \
  -f "${HERE}/Containerfile.${BACKEND}" "${HERE}"
