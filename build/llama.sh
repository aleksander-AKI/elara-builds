#!/usr/bin/env bash
# Builds llama.cpp's server from its source at a release tag, for one generation of NVIDIA graphics
# card or for the processor alone, and packs it with its licences:
#
#   build/llama.sh --tag b13209 --variant sm61    # dist/llama-b13209-linux-x64-sm61.tar.xz
#   build/llama.sh --tag b13209 --variant cpu     # for a PC without an NVIDIA card
#
# Variants: cpu, sm61, sm75, sm86, sm89 and sm120 (ARCHS below). A card's archive holds CUDA's
# runtime libraries too, so the PC needs only NVIDIA's driver. Built on Ubuntu 22.04, as CI does,
# the programs run on Ubuntu 22.04 and newer: Linux Mint 21 and 22, and Ubuntu under WSL2 on
# Windows. What the build needs is installed with apt first, as root or through sudo.
set -Eeuo pipefail

LLAMA_REPO=https://github.com/ggml-org/llama.cpp
CUDA_VERSION=12.9
CUDA_HOME=/usr/local/cuda-$CUDA_VERSION
# Only what building needs, not the whole toolkit. NVML's header is for llama.cpp's look at the card
# through the driver's management library, which it opens as it starts.
CUDA_PACKAGES=(cuda-nvcc-12-9 cuda-cudart-dev-12-9 cuda-cccl-12-9 libcublas-dev-12-9 cuda-driver-dev-12-9 cuda-nvml-dev-12-9)
# The libraries llama.cpp's CUDA backend links to, which go into a card's archive.
CUDA_RUNTIME=(libcudart.so.12 libcublas.so.12 libcublasLt.so.12)
# NVIDIA's repository signing key: cudatools <cudatools@nvidia.com>
CUDA_KEY=EB693B3035CD5710E231E123A4B469963BF863CC
# Newer than the CCCL in CUDA 12.9: llama.cpp's sorting, and its top-k, with which a mixture of
# experts picks its experts, take faster paths with it. llama.cpp's own CUDA 12 releases use this one.
CCCL_VERSION=v3.4.3
# The build tools, from PyPI: the same versions here and in CI.
CMAKE_VERSION=3.31.10
NINJA_VERSION=1.13.2

# What each card's build holds: the generation's own machine code ("-real"), and for some the portable
# form as well ("-virtual"), from which the driver compiles once for a newer card with no build here.
declare -A ARCHS=(
  [sm61]="61-real;61-virtual"
  [sm75]="75-real;75-virtual"
  [sm86]="86-real"
  [sm89]="89-real;89-virtual"
  [sm120]="120a-real"
)
declare -A ABOUT=(
  [cpu]="the processor alone, for a PC without an NVIDIA card"
  [sm61]="Pascal: GeForce GTX 10, Titan X and Titan Xp"
  [sm75]="Turing: GeForce RTX 20 and GTX 16"
  [sm86]="Ampere: GeForce RTX 30"
  [sm89]="Ada Lovelace: GeForce RTX 40"
  [sm120]="Blackwell: GeForce RTX 50"
)
VARIANTS="cpu sm61 sm75 sm86 sm89 sm120"

TAG=""
VARIANT=""
OUT=dist
JOBS=""
KEEP=0
WORK=""
APT_UPDATED=0

usage() { sed -n '2,11s/^# \{0,1\}//p' "${BASH_SOURCE[0]}"; }
die() {
  printf 'llama.sh: %s\n' "$*" >&2
  exit 1
}
step() { printf '\n== %s  (%s)\n' "$*" "$(date -u +%H:%M:%S)"; }
as_root() { if ((EUID == 0)); then "$@"; else sudo "$@"; fi; }

apt_install() {
  local missing=() p
  for p in "$@"; do
    dpkg-query -W -f='${Status}' "$p" 2>/dev/null | grep -q "ok installed" || missing+=("$p")
  done
  ((${#missing[@]})) || return 0
  if ((!APT_UPDATED)); then
    as_root apt-get update -q
    APT_UPDATED=1
  fi
  as_root env DEBIAN_FRONTEND=noninteractive apt-get install -y -q --no-install-recommends "${missing[@]}"
}

# NVIDIA's CUDA repository for this Ubuntu, after checking its signing key is the expected one.
nvidia_repository() {
  local version base tmp found
  # shellcheck source=/dev/null
  version=$(. /etc/os-release && printf '%s' "${VERSION_ID//./}")
  base=https://developer.download.nvidia.com/compute/cuda/repos/ubuntu$version/x86_64
  if grep -rqs "${base#https://}" /etc/apt/sources.list /etc/apt/sources.list.d/; then return; fi
  apt_install ca-certificates curl gnupg
  tmp=$(mktemp -d)
  curl -fsSL -o "$tmp/keyring.deb" "$base/cuda-keyring_1.1-1_all.deb"
  dpkg-deb -x "$tmp/keyring.deb" "$tmp/deb"
  found=$(gpg --show-keys --with-colons "$tmp/deb/usr/share/keyrings/cuda-archive-keyring.gpg" 2>/dev/null |
    awk -F: '$1 == "pub" { want = 1; next } want && $1 == "fpr" { print $10; want = 0 }')
  [[ $found == "$CUDA_KEY" ]] || die "NVIDIA's signing key is not the expected one ($CUDA_KEY): stopping."
  as_root install -D -m 644 "$tmp/deb/usr/share/keyrings/cuda-archive-keyring.gpg" /usr/share/keyrings/elara-builds-cuda.gpg
  printf 'deb [signed-by=/usr/share/keyrings/elara-builds-cuda.gpg] %s/ /\n' "$base" |
    as_root tee /etc/apt/sources.list.d/elara-builds-cuda.list >/dev/null
  rm -rf -- "$tmp"
  APT_UPDATED=0
}

dependencies() {
  step "What the build needs"
  apt_install build-essential ca-certificates git python3-venv binutils xz-utils
  if [[ $VARIANT == sm* ]]; then
    nvidia_repository
    apt_install "${CUDA_PACKAGES[@]}"
  fi
  python3 -m venv "$WORK/tools"
  "$WORK/tools/bin/pip" install --quiet --disable-pip-version-check "cmake==$CMAKE_VERSION" "ninja==$NINJA_VERSION"
  PATH="$WORK/tools/bin:$PATH"
  if [[ -z $JOBS ]]; then
    # Compiling CUDA's kernels takes up to about 2 GB a job.
    local memory
    memory=$(awk '/^MemTotal:/ { print int($2 / 1048576) }' /proc/meminfo)
    JOBS=$(nproc)
    if ((memory / 2 < JOBS)); then JOBS=$((memory / 2 > 1 ? memory / 2 : 1)); fi
  fi
}

SRC=""
BUILD=""
OPTIONS=()

build() {
  SRC=$WORK/llama.cpp
  BUILD=$WORK/build
  step "llama.cpp $TAG, from $LLAMA_REPO"
  git -c advice.detachedHead=false clone --quiet --depth 1 --branch "$TAG" "$LLAMA_REPO" "$SRC"
  OPTIONS=(
    -G Ninja
    -DCMAKE_BUILD_TYPE=Release
    # A shallow clone cannot count llama.cpp's commits, which its version is numbered by: the tag can.
    "-DLLAMA_BUILD_NUMBER=${TAG#b}"
    # Its pieces in one folder, each finding the others next to itself.
    -DBUILD_SHARED_LIBS=ON
    "-DCMAKE_INSTALL_RPATH=\$ORIGIN"
    -DCMAKE_BUILD_WITH_INSTALL_RPATH=ON
    # The processor's backend in a form for each family of x86 processor: it loads the best one the
    # PC can run, as llama.cpp's own releases do.
    -DGGML_BACKEND_DL=ON
    -DGGML_NATIVE=OFF
    -DGGML_CPU_ALL_VARIANTS=ON
    # Only the server, which Elara starts: no tests, examples, chat page or downloads of its own.
    -DLLAMA_BUILD_TESTS=OFF
    -DLLAMA_BUILD_EXAMPLES=OFF
    -DLLAMA_BUILD_UI=OFF
    -DLLAMA_USE_PREBUILT_UI=OFF
    -DLLAMA_OPENSSL=OFF
  )
  if [[ $VARIANT == sm* ]]; then
    OPTIONS+=(
      -DGGML_CUDA=ON
      -DGGML_CUDA_NCCL=OFF
      "-DCMAKE_CUDA_ARCHITECTURES=${ARCHS[$VARIANT]}"
      "-DCMAKE_CUDA_COMPILER=$CUDA_HOME/bin/nvcc"
      "-DGGML_CUDA_CCCL_VERSION=$CCCL_VERSION"
    )
  fi
  step "Configuring for $VARIANT, ${ABOUT[$VARIANT]}"
  cmake -S "$SRC" -B "$BUILD" "${OPTIONS[@]}"
  # The server, and the backends it loads as it starts: the card's, and the processor's in each form.
  local backends targets
  mapfile -t backends < <(ninja -C "$BUILD" -t targets all |
    sed -n 's/^\(ggml-cpu-[A-Za-z0-9_.]*\|ggml-cuda\): phony$/\1/p' | sort -u)
  ((${#backends[@]})) || die "the build has no backends to load: llama.cpp's build has changed"
  targets=(llama-server "${backends[@]}")
  step "Building ${targets[*]} with $JOBS jobs"
  cmake --build "$BUILD" --target "${targets[@]}" -j "$JOBS"
}

# The newest version of the C library any of the programs needs.
glibc_needed() {
  objdump -T "$@" 2>/dev/null | grep -o 'GLIBC_[0-9][0-9.]*' | sed 's/GLIBC_//' | sort -V | tail -n 1
}

pack() {
  local name=llama-$TAG-linux-x64-$VARIANT
  local dir=$WORK/pack/$name f
  step "Packing $name"
  mkdir -p "$dir/bin" "$dir/licenses"
  cp -a "$BUILD/bin/llama-server" "$dir/bin/"
  # The libraries, with the names they are found by: links stay links.
  cp -a "$BUILD/bin/"lib*.so* "$dir/bin/"
  cp "$SRC/LICENSE" "$dir/licenses/llama.cpp.txt"
  if [[ -d $SRC/licenses ]]; then
    for f in "$SRC/licenses/"*; do cp "$f" "$dir/licenses/llama.cpp-$(basename "$f").txt"; done
  fi
  local cuda=""
  if [[ $VARIANT == sm* ]]; then
    for f in "${CUDA_RUNTIME[@]}"; do cp -L "$CUDA_HOME/targets/x86_64-linux/lib/$f" "$dir/bin/$f"; done
    cat >"$dir/licenses/nvidia-cuda.txt" <<EOF
${CUDA_RUNTIME[*]} are NVIDIA's CUDA $CUDA_VERSION runtime libraries, redistributed with
llama.cpp as part of it under the NVIDIA CUDA Toolkit End User License Agreement, Attachment A
(the redistributable software): https://docs.nvidia.com/cuda/eula/
EOF
    cuda="CUDA $("$CUDA_HOME/bin/nvcc" --version | sed -n 's/.*release \([0-9.]*\), V\([0-9.]*\).*/\2/p'), CCCL $CCCL_VERSION, for ${ARCHS[$VARIANT]}"
  fi
  local glibc
  glibc=$(glibc_needed "$dir/bin/llama-server" "$dir/bin/"lib*.so*)
  {
    printf 'llama.cpp %s, commit %s, from %s\n' "$TAG" "$(git -C "$SRC" rev-parse HEAD)" "$LLAMA_REPO"
    printf 'For %s, %s\n' "$VARIANT" "${ABOUT[$VARIANT]}"
    if [[ -n $cuda ]]; then printf '%s\n' "$cuda"; fi
    # shellcheck source=/dev/null
    printf 'Built on %s with %s, CMake %s and Ninja %s; runs with glibc %s or newer\n' \
      "$(. /etc/os-release && printf '%s' "$PRETTY_NAME")" "$(gcc --version | head -n 1)" \
      "$CMAKE_VERSION" "$NINJA_VERSION" "$glibc"
    printf 'CMake options: %s\n' "${OPTIONS[*]}"
    if [[ -n ${GITHUB_RUN_ID:-} ]]; then
      printf 'Built by %s/%s/actions/runs/%s\n' "$GITHUB_SERVER_URL" "$GITHUB_REPOSITORY" "$GITHUB_RUN_ID"
    fi
  } >"$dir/BUILD.txt"
  check "$dir"
  mkdir -p "$OUT"
  # The same bytes for the same files: names sorted, owners and times fixed to the commit's.
  tar --sort=name --owner=0 --group=0 --numeric-owner --mtime="@$(git -C "$SRC" log -1 --format=%ct)" \
    -C "$WORK/pack" -cf - "$name" | xz -T0 -9 >"$OUT/$name.tar.xz"
  cp "$dir/BUILD.txt" "$OUT/$name.txt"
  printf '%s  %s\n' "$(du -h "$OUT/$name.tar.xz" | cut -f 1)" "$OUT/$name.tar.xz"
}

# The packed server starts from its own folder and finds everything it needs, but the driver's library,
# which the PC brings with NVIDIA's driver.
check() {
  local bin=$1/bin missing
  step "Checking it"
  missing=$(for f in "$bin/llama-server" "$bin/"lib*.so*; do LD_LIBRARY_PATH="" ldd "$f"; done |
    awk '$2 == "=>" && $3 == "not" { print $1 }' | sort -u | grep -vx 'libcuda.so.1' || true)
  [[ -z $missing ]] || die "libraries that are not found: ${missing//$'\n'/ }"
  "$bin/llama-server" --version
}

main() {
  while (($#)); do
    case $1 in
      --tag)
        TAG=${2:?--tag needs a llama.cpp release tag, such as b13209}
        shift
        ;;
      --variant)
        VARIANT=${2:?--variant needs one of: $VARIANTS}
        shift
        ;;
      --out)
        OUT=${2:?--out needs a folder}
        shift
        ;;
      --jobs)
        JOBS=${2:?--jobs needs a number}
        shift
        ;;
      --keep) KEEP=1 ;;
      -h | --help)
        usage
        exit 0
        ;;
      *) die "unknown option $1 (see --help)" ;;
    esac
    shift
  done
  [[ -n $VARIANT && " $VARIANTS " == *" $VARIANT "* ]] || die "--variant takes one of: $VARIANTS"
  [[ $TAG =~ ^b[0-9]+$ ]] || die "--tag takes a llama.cpp release tag such as b13209"
  [[ -z $JOBS || $JOBS =~ ^[1-9][0-9]*$ ]] || die "--jobs takes a number"
  [[ $(uname -m) == x86_64 ]] || die "this builds for x86-64 PCs, on one"
  OUT=$(realpath -m -- "$OUT")
  WORK=$(mktemp -d "${TMPDIR:-/tmp}/llama-build.XXXXXX")
  if ((KEEP)); then
    printf 'Working in %s, kept afterwards\n' "$WORK"
  else
    trap 'rm -rf -- "$WORK"' EXIT
  fi
  dependencies
  build
  pack
}

main "$@"
