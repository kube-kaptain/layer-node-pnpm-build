#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
# Copyright (c) 2025-2026 Kaptain contributors (Fred Cooke)
#
# node-pnpm-update-lock.bash
#
# Writes the package's pnpm-lock.yaml, choosing the newest releases that are
# old enough to use. From layer-node-pnpm-build.
#
#   kaptain-out/node-pnpm-update-lock.bash
#
# Run it from the repository root, by hand, when package.json changes or
# when the dependencies are to be brought up to date. It is not part of the
# build: the build only installs from the lockfile it finds, after pnpm has
# checked it.
#
# A build puts this script in the output folder, so one build has to have
# been run before it is there.
#
# pnpm resolves inside the image-node-pnpm image, which refuses any release
# published in the last two weeks. Resolving reads the registry's record of
# each package. It installs nothing and runs no code from any package.
#
# Only package.json is given to pnpm, in a folder of its own, so nothing it
# does can reach the source. The lockfile there is now is not given to it:
# every run resolves afresh, to the newest of what is old enough.
#
# pnpm-workspace.yaml goes with it where there is one, and so does each
# patch file it names under patchedDependencies: pnpm writes a patch's hash
# into the lockfile, so it has to be able to read it. A patch is read and
# not run.
#
# Config, all optional, under user-data.node-pnpm-build in
# kaptainpm/final/KaptainPM.yaml: sourceSubPath and builderImage, as for the
# build.
#
# Inputs (environment variables):
#   IMAGE_BUILD_COMMAND  - podman or docker (default: whichever is found)
#   OUTPUT_SUB_PATH      - Work folder (default: kaptain-out)
#
set -euo pipefail

# The same builder the build uses. See node-pnpm-build.bash.
DEFAULT_BUILDER_IMAGE="ghcr.io/kube-kaptain/image/image-node-pnpm:24.22.3.1@sha256:560f514a9174d3f585feb02387c261591ad4fcaf5638c9f0bb51a0db9ae86c00"
DEFAULT_SOURCE_SUB_PATH="src/package"

OUTPUT_SUB_PATH="${OUTPUT_SUB_PATH:-kaptain-out}"
FINAL_KPM="kaptainpm/final/KaptainPM.yaml"
USER_DATA_KEY="node-pnpm-build"

if [[ -z "${IMAGE_BUILD_COMMAND:-}" ]]; then
  if command -v podman > /dev/null 2>&1; then
    IMAGE_BUILD_COMMAND="podman"
  else
    IMAGE_BUILD_COMMAND="docker"
  fi
fi

source_sub_path=""
builder_image=""
if [[ -f "${FINAL_KPM}" ]]; then
  source_sub_path="$(yq ".user-data.${USER_DATA_KEY}.sourceSubPath // \"\"" "${FINAL_KPM}")"
  builder_image="$(yq ".user-data.${USER_DATA_KEY}.builderImage // \"\"" "${FINAL_KPM}")"
fi
source_sub_path="${source_sub_path:-${DEFAULT_SOURCE_SUB_PATH}}"
builder_image="${builder_image:-${DEFAULT_BUILDER_IMAGE}}"

if [[ ! -f "${source_sub_path}/package.json" ]]; then
  echo "Run this from the repository root: ${source_sub_path}/package.json is not here" >&2
  exit 1
fi

echo "=== Node Pnpm Update Lock ==="
echo "Source: ${source_sub_path}"
echo "Builder: ${builder_image}"
echo "============================="

# A folder of its own for each run, so that an earlier run's lockfile is
# never there to be kept.
work_dir="${OUTPUT_SUB_PATH}/node-pnpm-update-lock/$(date -u '+%Y%m%dT%H%M%SZ')"
mkdir -p "${work_dir}"
cp "${source_sub_path}/package.json" "${work_dir}/package.json"
if [[ -f "${source_sub_path}/pnpm-workspace.yaml" ]]; then
  cp "${source_sub_path}/pnpm-workspace.yaml" "${work_dir}/pnpm-workspace.yaml"

  # Each patch file it names, to the same place under the work folder. Only
  # a file inside the package is taken.
  patches="$(yq '(.patchedDependencies // {}) | .[]' "${source_sub_path}/pnpm-workspace.yaml")"
  while IFS= read -r patch; do
    [[ -z "${patch}" ]] && continue
    case "${patch}" in
      /*|..|../*|*/..|*/../*)
        echo "pnpm-workspace.yaml names a patch outside the package, which is not taken: ${patch}" >&2
        exit 1
        ;;
    esac
    if [[ ! -f "${source_sub_path}/${patch}" ]]; then
      echo "pnpm-workspace.yaml names a patch that is not there: ${source_sub_path}/${patch}" >&2
      exit 1
    fi
    mkdir -p "${work_dir}/$(dirname "${patch}")"
    cp "${source_sub_path}/${patch}" "${work_dir}/${patch}"
    echo "Patch: ${patch}"
  done <<< "${patches}"
fi

# CI is unset for this one run: with it set, pnpm takes a lockfile as it
# stands and refuses to change it, which is right for a build and wrong here.
"${IMAGE_BUILD_COMMAND}" run --rm \
  -e CI= \
  -v "$(pwd)/${work_dir}:/work" \
  "${builder_image}" pnpm install --lockfile-only --ignore-scripts --no-frozen-lockfile

cp "${work_dir}/pnpm-lock.yaml" "${source_sub_path}/pnpm-lock.yaml"
echo "Wrote ${source_sub_path}/pnpm-lock.yaml"
