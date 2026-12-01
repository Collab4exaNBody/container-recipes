# ROCm/HIP image for onika + exaNBody (+ optional exaStamp)
#
# Ubuntu 24.04 + pinned ROCm from repo.radeon.com, with only the packages the
# HIP build needs (instead of the ~20 GB rocm/dev-ubuntu image).
#
# Stages:
#   deps     : GCC 13, CMake 3.28, OpenMPI, yaml-cpp + ROCm HIP toolchain
#   src-git  : sources cloned from GitHub (default)
#   src-local: sources copied from local checkouts (--build-context)
#   build    : configure / build / install into /opt   (dev image: --target build)
#   runtime  : ROCm runtime libs + /opt installs only   (default target)
#
# Build with build_image.sh --backend hip (needs --format docker for the SHELL instruction).
# Run on an AMD GPU node:
#   podman run --rm -it --device /dev/kfd --device /dev/dri --group-add keep-groups \
#       --security-opt seccomp=unconfined -v $PWD:/work exanb:hip exaStamp input.msp

ARG UBUNTU_VERSION=24.04
ARG UBUNTU_CODENAME=noble
ARG ROCM_VERSION=7.2.4
ARG SRC=git

############################################################################
FROM docker.io/library/ubuntu:${UBUNTU_VERSION} AS rocm-repo
ARG UBUNTU_CODENAME
ARG ROCM_VERSION
ENV DEBIAN_FRONTEND=noninteractive
RUN apt-get update \
 && apt-get install -y --no-install-recommends ca-certificates wget gpg \
 && mkdir -p /etc/apt/keyrings \
 && wget -qO - https://repo.radeon.com/rocm/rocm.gpg.key | gpg --dearmor > /etc/apt/keyrings/rocm.gpg \
 && echo "deb [arch=amd64 signed-by=/etc/apt/keyrings/rocm.gpg] https://repo.radeon.com/rocm/apt/${ROCM_VERSION} ${UBUNTU_CODENAME} main" \
      > /etc/apt/sources.list.d/rocm.list \
 && printf 'Package: *\nPin: origin repo.radeon.com\nPin-Priority: 600\n' > /etc/apt/preferences.d/rocm-pin-600 \
 && rm -rf /var/lib/apt/lists/*
ENV ROCM_PATH=/opt/rocm \
    PATH=/opt/rocm/bin:${PATH} \
    OMPI_ALLOW_RUN_AS_ROOT=1 OMPI_ALLOW_RUN_AS_ROOT_CONFIRM=1 \
    OMPI_MCA_rmaps_base_oversubscribe=1

############################################################################
FROM rocm-repo AS deps
ARG WITH_HIPFFT=ON
RUN apt-get update \
 && apt-get install -y --no-install-recommends \
        build-essential cmake git pkg-config \
        libyaml-cpp-dev libopenmpi-dev openmpi-bin \
        zlib1g-dev libbz2-dev liblzma-dev libopenblas-dev liblapack-dev \
        rocm-hip-runtime-dev roctracer-dev \
        $( [ "${WITH_HIPFFT}" = "ON" ] && echo hipfft-dev ) \
 && rm -rf /var/lib/apt/lists/* \
 && hipcc --version
ENV HIPCXX=/opt/rocm/lib/llvm/bin/clang++

############################################################################
FROM deps AS src-git
ARG ONIKA_REPO=https://github.com/Collab4exaNBody/onika.git
ARG ONIKA_REF=main
ARG EXANBODY_REPO=https://github.com/Collab4exaNBody/exaNBody.git
ARG EXANBODY_REF=main
ARG EXASTAMP_REPO=https://github.com/Collab4exaNBody/exaStamp.git
ARG EXASTAMP_REF=main
ARG BUILD_EXASTAMP=ON
# *_REF: branch, tag or commit SHA. build_image.sh resolves branches to SHAs,
# so a new push changes the build arg and invalidates this cached layer.
RUN fetch() { git init -q "$3" && git -C "$3" fetch -q --depth 1 "$1" "$2" \
              && git -C "$3" checkout -q FETCH_HEAD \
              && echo "$1 $2 $(git -C "$3" rev-parse HEAD)" | tee "$3/.source_commit" ; } \
 && fetch ${ONIKA_REPO}    ${ONIKA_REF}    /src/onika \
 && fetch ${EXANBODY_REPO} ${EXANBODY_REF} /src/exaNBody \
 && if [ "${BUILD_EXASTAMP}" = "ON" ]; then \
      fetch ${EXASTAMP_REPO} ${EXASTAMP_REF} /src/exaStamp ; \
    else mkdir -p /src/exaStamp ; fi

############################################################################
# Requires --build-context onika=... exanbody=... exastamp=...
FROM deps AS src-local
COPY --from=onika    . /src/onika
COPY --from=exanbody . /src/exaNBody
COPY --from=exastamp . /src/exaStamp

############################################################################
FROM src-${SRC} AS build
# setup-env.sh scripts are bash scripts
SHELL ["/bin/bash", "-c"]
ARG BUILD_EXASTAMP=ON
ARG BUILD_TYPE=Release
# gfx90a: MI250X (Adastra); gfx942: MI300A/X; ';'-separated list allowed
ARG GPU_ARCH=gfx90a
# native fp64 atomicMin/Max: ON for gfx90a / gfx942
ARG GPU_ATOMIC_MIN_MAX_DOUBLE=ON
# host CPU flags (Zen3 / Zen4 are x86-64-v3 compatible)
ARG ARCH_FLAGS="-march=x86-64-v3"
ARG NJOBS=8
ARG BUILD_KEEP_GOING=OFF
ARG EXANB_CMAKE_ARGS="-DEXANB_BUILD_CONTRIB_MD=ON -DEXANB_BUILD_MICROSTAMP=ON -DEXANB_BUILD_CONTRIB_PI=ON -DEXANB_BUILD_MICROCOSMOS=ON -DSNAP_CPU_USE_LOCKS=ON -DSNAP_FP32_MATH=OFF"
# LCHBOP disabled: uses the deprecated Grid::particle_type() (always returns type 0)
ARG XSP_CMAKE_ARGS="-DEXASTAMP_MLIP_SNAP_BUILD=ON -DEXASTAMP_MLIP_MTP_BUILD=ON -DEXASTAMP_MLIP_POD_BUILD=ON -DEXASTAMP_DEEPMD_BLAS=ON -DONIKA_BUILD_exaStampLCHBOP=OFF"

# make HIP clang use the system GCC 13 headers explicitly
RUN echo "--gcc-install-dir=$(dirname $(g++ -print-libgcc-file-name))" > /etc/hip-gcc-flag

RUN cmake -S /src/onika -B /build/onika \
        -DCMAKE_BUILD_TYPE=${BUILD_TYPE} \
        -DCMAKE_INSTALL_PREFIX=/opt/onika \
        -DONIKA_ARCH_FLAGS="${ARCH_FLAGS}" \
        -DONIKA_BUILD_CUDA=ON -DONIKA_ENABLE_HIP=ON \
        -DCMAKE_HIP_ARCHITECTURES="${GPU_ARCH}" \
        -DCMAKE_HIP_FLAGS="$(cat /etc/hip-gcc-flag)" \
        -DONIKA_HAS_GPU_ATOMIC_MIN_MAX_DOUBLE=${GPU_ATOMIC_MIN_MAX_DOUBLE} \
 && cmake --build /build/onika -j ${NJOBS} --target install

RUN source /opt/onika/bin/setup-env.sh || true ; \
    cmake -S /src/exaNBody -B /build/exaNBody \
        -DCMAKE_BUILD_TYPE=${BUILD_TYPE} \
        -DCMAKE_INSTALL_PREFIX=/opt/exaNBody \
        -Donika_DIR=/opt/onika \
        -DONIKA_USE_HIP=ON \
        -DCMAKE_HIP_FLAGS="$(cat /etc/hip-gcc-flag)" \
        ${EXANB_CMAKE_ARGS} \
 && cmake --build /build/exaNBody -j ${NJOBS} --target install

RUN if [ "${BUILD_EXASTAMP}" = "ON" ]; then \
      source /opt/exaNBody/bin/setup-env.sh || true ; \
      cmake -S /src/exaStamp -B /build/exaStamp \
          -DCMAKE_BUILD_TYPE=${BUILD_TYPE} \
          -DCMAKE_INSTALL_PREFIX=/opt/exaStamp \
          -DexaNBody_DIR=/opt/exaNBody \
          -DCMAKE_HIP_FLAGS="$(cat /etc/hip-gcc-flag)" \
          ${XSP_CMAKE_ARGS} \
   && cmake --build /build/exaStamp -j ${NJOBS} --target install \
            $( [ "${BUILD_KEEP_GOING}" = "ON" ] && echo -- -k ) ; \
    fi && mkdir -p /opt/exaStamp \
 && for p in onika exaNBody exaStamp ; do \
      [ -f /src/$p/.source_commit ] && cp /src/$p/.source_commit /opt/$p/SOURCE_COMMIT || true ; \
    done

# GPU objects actually produced (sanity check, visible in build log)
RUN echo "HIP objects: onika=$(find /build/onika -name '*.cu.o' | wc -l)" \
         "exaNBody=$(find /build/exaNBody -name '*.cu.o' | wc -l)" \
         "exaStamp=$(find /build/exaStamp -name '*.cu.o' 2>/dev/null | wc -l)"

ENV PATH=/opt/exaStamp/bin:/opt/exaNBody/bin:/opt/onika/bin:${PATH}
WORKDIR /work

############################################################################
FROM rocm-repo AS runtime
ARG WITH_HIPFFT=ON
RUN apt-get update \
 && apt-get install -y --no-install-recommends \
        libyaml-cpp0.8 openmpi-bin libopenmpi3t64 libgomp1 zlib1g libbz2-1.0 liblzma5 \
        libopenblas0 liblapack3 \
        rocm-hip-runtime roctracer rocminfo \
        $( [ "${WITH_HIPFFT}" = "ON" ] && echo hipfft ) \
 && rm -rf /var/lib/apt/lists/*
COPY --from=build /opt/onika    /opt/onika
COPY --from=build /opt/exaNBody /opt/exaNBody
COPY --from=build /opt/exaStamp  /opt/exaStamp
ENV PATH=/opt/exaStamp/bin:/opt/exaNBody/bin:/opt/onika/bin:${PATH}
WORKDIR /work
