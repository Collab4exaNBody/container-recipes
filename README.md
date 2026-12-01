# container-recipes

Container images (Podman or Docker) to build and run [onika](https://github.com/Collab4exaNBody/onika),
[exaNBody](https://github.com/Collab4exaNBody/exaNBody) and, optionally, [exaStamp](https://github.com/Collab4exaNBody/exaStamp).
All images are based on Ubuntu 24.04 (GCC 13, CMake 3.28, OpenMPI, yaml-cpp), like the GitHub CI runners.

| Folder | Variant | Toolchain | Image tag |
|---|---|---|---|
| `cpu/` | `--compiler gcc` (default) | GCC 13 + libgomp | `exanb:cpu-gcc` |
| `cpu/` | `--compiler clang` | clang 18 + libomp | `exanb:cpu-clang` |
| `gpu/` | `--backend hip` | ROCm 7.2.4 (HIP clang), default arch `gfx90a` (MI250X) | `exanb:hip` |
| `gpu/` | `--backend cuda` | CUDA 13.3.0 (nvcc), default arch `80` (A100) | `exanb:cuda` |

`--dev` builds the `build` stage instead (toolchain + sources in `/src` + build trees in `/build`),
tagged `<tag>-dev`. The default image only keeps the runtime libraries and the installs in `/opt`.

Compiling for a GPU architecture does not need that GPU, nor any GPU, on the build machine.

## Build

```bash
cpu/build_image.sh                       # GitHub main branches, GCC
cpu/build_image.sh --compiler clang
gpu/build_image.sh --backend hip
gpu/build_image.sh --backend cuda --gpu-arch 90
```

Common options (`cpu/` and `gpu/`):

| Option | Effect |
|---|---|
| `--onika-ref R`, `--exanbody-ref R`, `--exastamp-ref R` | branch, tag or SHA to build (default `main`). Branches are resolved to a SHA, so a new push is always fetched. |
| `--local` | build the local checkouts instead: `$EXANBODY_ROOT/{onika,exaNBody,exaStamp}` (default `EXANBODY_ROOT`: the directory that contains `container-recipes/`) |
| `--no-exastamp` | onika + exaNBody only |
| `--dev` | keep toolchain and build trees (`-dev` tag) |
| `-k` | exaStamp: keep building after an error, to collect all errors in one log |
| `-j N`, `--native` | parallel jobs, `-march=native` (non-portable image) |
| `-t TAG` | image tag |
| `-- ARGS` | passed to `podman build` (e.g. `-- --no-cache`, `-- --build-arg XSP_CMAKE_ARGS="..."`) |

GPU-only options: `--gpu-arch` (`gfx90a`, `gfx942`, ... / `80`, `90`, ...), `--rocm VERSION`,
`--cuda VERSION`, `--no-hipfft`.

Keep a log of the build: `cpu/build_image.sh ... 2>&1 | tee image_build.log`.
A failed build of any of the three codes fails the image build.

Each image records what it was built from: labels `org.exanb.*` (`podman inspect`) and `/opt/<code>/SOURCE_COMMIT`.

## Run

```bash
# CPU
podman run --rm -it -v $PWD:/work exanb:cpu-gcc exaStamp input.msp

# AMD GPU
podman run --rm -it --device /dev/kfd --device /dev/dri --group-add keep-groups \
    --security-opt seccomp=unconfined -v $PWD:/work exanb:hip exaStamp input.msp

# NVIDIA GPU (NVIDIA Container Toolkit, CDI)
podman run --rm -it --device nvidia.com/gpu=all -v $PWD:/work exanb:cuda exaStamp input.msp
```

## Tests (CPU)

`cpu/run_tests.sh` runs the onika and exaNBody `ctest` suites in a `-dev` image:

```bash
cpu/build_image.sh --compiler clang --dev --local
cpu/run_tests.sh --compiler clang                     # onika + exaNBody
cpu/run_tests.sh --compiler clang --project exaNBody -R snap -j 8
```

It runs the container with `--shm-size=1g` (the default 64 MB `/dev/shm` is too small for multi-rank
MPI tests) and sets `OMP_TOOL_LIBRARIES` (see below). EGL tests are excluded, since EGLRender is not in the image.

## Known issues

- **clang / libomp and onika's OMPT profiling**: LLVM's libomp only looks for `ompt_start_tool` in
  libraries loaded after itself, and libonika is loaded before it. Runs with profiling enabled then
  crash, unless the tool library is named explicitly:
  `export OMP_TOOL_LIBRARIES=/opt/onika/lib/libonika.so`. GCC's libgomp has no OMPT and ignores it.
- **LCHBOP** (exaStamp) is disabled (`-DONIKA_BUILD_exaStampLCHBOP=OFF`) in the GPU images
  (its `Grid::particle_type()` always returns 0) and in the CPU clang image (it does not build with clang).
- `podman build` needs `--format docker` (set by the scripts): the OCI format ignores the `SHELL`
  instruction, and `setup-env.sh` needs bash.
