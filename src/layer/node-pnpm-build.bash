#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
# Copyright (c) 2025-2026 Kaptain contributors (Fred Cooke)
#
# node-pnpm-build.bash
#
# preDockerPrepare hook from layer-node-pnpm-build. Builds the consuming
# project's JavaScript package with pnpm and puts what it made in each
# platform's Docker build context, so the Dockerfile only has to copy it in:
#
#   1. Copies out of their images any npm packages the project is handed as
#      files in images. Those images are made into containers and never
#      started.
#   2. Runs the image-node-pnpm image on this machine, natively, with the
#      package's source mounted read-only. Inside it
#      node-pnpm-build-in-builder.bash installs what the lockfile names,
#      runs the package's scripts, and packs it if asked.
#   3. Copies what was asked for into <output>/docker-linux-amd64/substituted/
#      and <output>/docker-linux-arm64/substituted/, which are the folders
#      the Docker build builds from. It is the same for both: nothing a
#      JavaScript build makes is particular to a platform.
#
# Nothing is built during the Docker build, so neither platform's build runs
# node under emulation.
#
# Nothing younger than two weeks is installed. The builder image carries
# that rule, and pnpm checks the lockfile against the registry's record of
# publish times before it fetches anything the lockfile names.
#
# Consumer config, all optional, under user-data.node-pnpm-build in
# kaptainpm/final/KaptainPM.yaml:
#
#   sourceSubPath       Where the package is: the folder holding package.json
#                       and pnpm-lock.yaml (default: src/package)
#   builderImage        The image-node-pnpm image to build with (default: the
#                       version pinned below)
#   scripts             The package.json scripts to run, in order, as a list
#                       (default: check, build and test, each if the package
#                       has it)
#   packagesFromImages  npm packages to add beside the installed ones, each
#                       handed over as a packed file in an image. A list of:
#                         image  The image holding the package
#                         file   The packed package's path in the image
#   pack                true to pack the package and copy it, as
#                       <package name>.tgz, into each Docker build context
#                       (default: false)
#   copyToContext       What else to copy into each Docker build context. A
#                       list of:
#                         from  A file or folder the build made, relative to
#                               the package's folder
#                         to    Its path in the Docker build context
#
# Inputs (environment variables):
#   IMAGE_BUILD_COMMAND                 - podman or docker
#   VERSION                             - The build's version (optional)
#   OUTPUT_SUB_PATH                     - Build output directory (default: kaptain-out)
#   DOCKER_CONTEXT_SUB_PATH_LINUX_AMD64 - amd64 Docker build context
#   DOCKER_CONTEXT_SUB_PATH_LINUX_ARM64 - arm64 Docker build context
#
set -euo pipefail

# The builder this layer version is known to work with. Raise it here, and
# only to a release at least two weeks old. The digest is the one the tag
# names for both platforms together.
DEFAULT_BUILDER_IMAGE="ghcr.io/kube-kaptain/image/image-node-pnpm:24.22.3.1@sha256:560f514a9174d3f585feb02387c261591ad4fcaf5638c9f0bb51a0db9ae86c00"
DEFAULT_SOURCE_SUB_PATH="src/package"

IMAGE_BUILD_COMMAND="${IMAGE_BUILD_COMMAND:?IMAGE_BUILD_COMMAND is required}"
OUTPUT_SUB_PATH="${OUTPUT_SUB_PATH:-kaptain-out}"
DOCKER_CONTEXT_SUB_PATH_LINUX_AMD64="${DOCKER_CONTEXT_SUB_PATH_LINUX_AMD64:-${OUTPUT_SUB_PATH}/docker-linux-amd64/substituted}"
DOCKER_CONTEXT_SUB_PATH_LINUX_ARM64="${DOCKER_CONTEXT_SUB_PATH_LINUX_ARM64:-${OUTPUT_SUB_PATH}/docker-linux-arm64/substituted}"

FINAL_KPM="kaptainpm/final/KaptainPM.yaml"
USER_DATA_KEY="node-pnpm-build"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

if [[ ! -f "${FINAL_KPM}" ]]; then
  echo "KaptainPM file not found: ${FINAL_KPM}" >&2
  exit 1
fi

# Print a user-data value, empty if unset
user_data() {
  yq ".user-data.${USER_DATA_KEY}.$1 // \"\"" "${FINAL_KPM}"
}

source_sub_path="$(user_data sourceSubPath)"
source_sub_path="${source_sub_path:-${DEFAULT_SOURCE_SUB_PATH}}"

builder_image="$(user_data builderImage)"
builder_image="${builder_image:-${DEFAULT_BUILDER_IMAGE}}"

pack="$(user_data pack)"
pack="${pack:-false}"

# One script name to a line. Empty leaves the choice to the builder script.
scripts="$(yq ".user-data.${USER_DATA_KEY}.scripts // [] | .[]" "${FINAL_KPM}" | tr '\n' ' ')"

if [[ ! -f "${source_sub_path}/package.json" ]]; then
  echo "No package.json in ${source_sub_path}" >&2
  echo "Put the package there, or set user-data.${USER_DATA_KEY}.sourceSubPath in KaptainPM.yaml" >&2
  exit 1
fi
if [[ ! -f "${source_sub_path}/pnpm-lock.yaml" ]]; then
  echo "No pnpm-lock.yaml in ${source_sub_path}: run ${SCRIPT_DIR}/node-pnpm-update-lock.bash" >&2
  exit 1
fi

# npm wants three numbers. 1.1 becomes 1.1.0, and 1.1-PRERELEASE becomes
# 1.1.0-PRERELEASE.
package_version=""
if [[ -n "${VERSION:-}" ]]; then
  numbers="${VERSION%%-*}"
  suffix=""
  [[ "${VERSION}" == *-* ]] && suffix="-${VERSION#*-}"
  dots="${numbers//[^.]/}"
  while [[ ${#dots} -lt 2 ]]; do
    numbers="${numbers}.0"
    dots="${dots}."
  done
  package_version="${numbers}${suffix}"
fi

echo "=== Node Pnpm Build ==="
echo "Source: ${source_sub_path}"
echo "Builder: ${builder_image}"
echo "Scripts: ${scripts:-check, build and test, each if the package has it}"
echo "Package version: ${package_version:-as in package.json}"
echo "Pack: ${pack}"
echo "======================="

work_dir="${OUTPUT_SUB_PATH}/node-pnpm-build"
mkdir -p "${work_dir}/out" "${work_dir}/packages"

# Packages handed over as files in images. An image like that has nothing in
# it to run and no command of its own, and create wants one named.
count=0
while IFS=$'\t' read -r image file; do
  [[ -n "${image}" ]] || continue
  if [[ -z "${file}" ]]; then
    echo "user-data.${USER_DATA_KEY}.packagesFromImages: ${image} has no file" >&2
    exit 1
  fi
  count=$((count + 1))
  container=$("${IMAGE_BUILD_COMMAND}" create "${image}" /nothing)
  "${IMAGE_BUILD_COMMAND}" cp "${container}:${file}" "${work_dir}/packages/${count}.tgz"
  "${IMAGE_BUILD_COMMAND}" rm "${container}" > /dev/null
  echo "Took ${file} from ${image}"
done < <(yq ".user-data.${USER_DATA_KEY}.packagesFromImages // [] | .[] | [.image, .file // \"\"] | @tsv" "${FINAL_KPM}")

# The source is mounted read-only. The build happens in a copy in the output
# folder, and writes nowhere else.
"${IMAGE_BUILD_COMMAND}" run --rm \
  -e SCRIPTS="${scripts}" \
  -e PACK="${pack}" \
  -e PACKAGE_VERSION="${package_version}" \
  -v "$(pwd)/${source_sub_path}:/src:ro" \
  -v "$(pwd)/${work_dir}/packages:/packages:ro" \
  -v "${SCRIPT_DIR}/node-pnpm-build-in-builder.bash:/node-pnpm-build-in-builder.bash:ro" \
  -v "$(pwd)/${work_dir}/out:/out" \
  "${builder_image}" bash /node-pnpm-build-in-builder.bash

for context_dir in "${DOCKER_CONTEXT_SUB_PATH_LINUX_AMD64}" "${DOCKER_CONTEXT_SUB_PATH_LINUX_ARM64}"; do
  mkdir -p "${context_dir}"
  if [[ "${pack}" == "true" ]]; then
    for packed in "${work_dir}/out/packed/"*.tgz; do
      cp "${packed}" "${context_dir}/$(basename "${packed}")"
      echo "Copied $(basename "${packed}") to ${context_dir}/"
    done
  fi
  while IFS=$'\t' read -r from to; do
    [[ -n "${from}" ]] || continue
    if [[ -z "${to}" ]]; then
      echo "user-data.${USER_DATA_KEY}.copyToContext: ${from} has no to" >&2
      exit 1
    fi
    made="${work_dir}/out/package/${from}"
    if [[ -d "${made}" ]]; then
      mkdir -p "${context_dir}/${to}"
      cp -R "${made}/." "${context_dir}/${to}/"
    elif [[ -f "${made}" ]]; then
      mkdir -p "$(dirname "${context_dir}/${to}")"
      cp "${made}" "${context_dir}/${to}"
    else
      echo "The build made no ${from}, which user-data.${USER_DATA_KEY}.copyToContext asks for" >&2
      exit 1
    fi
    echo "Copied ${from} to ${context_dir}/${to}"
  done < <(yq ".user-data.${USER_DATA_KEY}.copyToContext // [] | .[] | [.from, .to // \"\"] | @tsv" "${FINAL_KPM}")
done

echo "Node pnpm build complete"
