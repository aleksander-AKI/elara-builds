# Elara's builds

llama.cpp's server, built for each generation of NVIDIA graphics card, for Elara: a personal assistant
that runs on a PC at home. Each release is built here in the open, by this repository's own workflow,
from llama.cpp's unchanged source at one of [its release tags](https://github.com/ggml-org/llama.cpp/releases).

| Archive | For |
|---|---|
| `llama-<tag>-linux-x64-sm61.tar.xz` | Pascal: GeForce GTX 10, Titan X and Titan Xp |
| `llama-<tag>-linux-x64-sm75.tar.xz` | Turing: GeForce RTX 20 and GTX 16 |
| `llama-<tag>-linux-x64-sm86.tar.xz` | Ampere: GeForce RTX 30 |
| `llama-<tag>-linux-x64-sm89.tar.xz` | Ada Lovelace: GeForce RTX 40 |
| `llama-<tag>-linux-x64-sm120.tar.xz` | Blackwell: GeForce RTX 50 |
| `llama-<tag>-linux-x64-cpu.tar.xz` | a PC without an NVIDIA card |

A card's archive holds that generation's own machine code, so nothing is compiled when the server first
starts, and CUDA 12.9's runtime libraries, so the PC needs only NVIDIA's driver: the 575 branch or newer
(580 is the last for Pascal). Every archive holds the processor's part in a form for each family of x86
processor, of which the server loads the best one the PC runs. Built on Ubuntu 22.04, the programs run
on Ubuntu 22.04 and newer: Linux Mint 21 and 22, and Ubuntu under WSL2 on Windows.

Each archive's `BUILD.txt` says how it was built: llama.cpp's commit, CUDA's version, the options and
the workflow run.

## Checking a download

```sh
sha256sum -c SHA256SUMS --ignore-missing
```

Elara does not go by `SHA256SUMS`, which lives in the same release as the archives: each version of
Elara names the SHA-256 of every archive it uses, taken when the release was published, and refuses an
archive that has changed since.

## Building

In GitHub: Actions, llama.cpp, Run workflow, with llama.cpp's release tag, such as `b13209`. It builds
every variant at once and publishes them as the release `llama-<tag>`. On Ubuntu 22.04 or newer, one
variant at a time:

```sh
build/llama.sh --tag b13209 --variant sm61
```

## Elara for Windows

The workflow Elara for Windows builds Elara's Setup for Windows from her own repository, which is private:
it reads it with the owner's token, and publishes Setup only as a 7-Zip archive encrypted with the
owner's passphrase, its file names encrypted too. Neither her source nor her app is published in the
clear: a release `elara-windows-<commit>` holds the archive and its SHA-256, and only the passphrase
opens it.

It needs two secrets of this repository (Settings, Secrets and variables, Actions):

| Secret | What |
|---|---|
| `ELARA_SOURCE_TOKEN` | A fine-grained token that reads the contents of aleksander-AKI/elara, and nothing else |
| `ELARA_RELEASE_KEY` | A passphrase of 20 characters or more, kept by the owner, that opens what is built |

In GitHub: Actions, Elara for Windows, Run workflow, with Elara's commit or branch.

## Licences

The scripts here are under the MIT licence (`LICENSE`). llama.cpp is under the MIT licence: its
licences are in each archive's `licenses` folder. CUDA's runtime libraries are NVIDIA's, redistributed
with llama.cpp under the [CUDA Toolkit End User License Agreement](https://docs.nvidia.com/cuda/eula/),
Attachment A.
