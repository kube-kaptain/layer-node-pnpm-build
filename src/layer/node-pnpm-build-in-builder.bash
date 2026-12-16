#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
# Copyright (c) 2025-2026 Kaptain contributors (Fred Cooke)
#
# node-pnpm-build-in-builder.bash
#
# Runs inside the image-node-pnpm image, started by node-pnpm-build.bash.
# Installs what the lockfile names, adds any packages it was handed as
# files, runs the package's scripts, and packs the package if asked.
#
# The source is mounted read-only at /src and copied to /out/package, so
# everything the build makes stays in the output folder, where it can be
# looked at afterwards.
#
# Install scripts are never run: not the dependencies', which pnpm does not
# run unless told to, and not the package's own. They are the usual way a
# bad release does harm.
#
# Inputs (environment variables):
#   SCRIPTS         - The package.json scripts to run, in order, separated by
#                     spaces (default: check, build and test, each if the
#                     package has it)
#   PACK            - true to pack the package into /out/packed
#   PACKAGE_VERSION - The version to give the package (optional: left as it
#                     is in package.json if not set)
#
# Inputs (files):
#   /packages/*.tgz - Packed npm packages to add beside the installed ones
#
# Output:
#   /out/package                   - The package, built
#   /out/packed/<package name>.tgz - The package, packed, if asked
#
set -euo pipefail

SCRIPTS="${SCRIPTS:-}"
PACK="${PACK:-false}"

mkdir -p /out/package
cp -R /src/. /out/package/
cd /out/package

# One field of a package.json read from standard input
package_field() {
  node -e 'const made = JSON.parse(require("fs").readFileSync(0, "utf8")); const value = made[process.argv[1]]; process.stdout.write(typeof value === "string" ? value : "");' "$1"
}

# Whether this package has a script of the name given
has_script() {
  node -e 'const made = JSON.parse(require("fs").readFileSync("package.json", "utf8")); process.exit(made.scripts && made.scripts[process.argv[1]] ? 0 : 1);' "$1"
}

echo "--- Install"
pnpm install --frozen-lockfile --ignore-scripts

# Packages handed over as files are this project's own, built and versioned
# elsewhere. They are not in the lockfile: each is unpacked beside what was
# installed, under the name its own package.json gives.
for packed in /packages/*.tgz; do
  [[ -f "${packed}" ]] || continue
  name=$(tar -xzOf "${packed}" package/package.json | package_field name)
  if [[ -z "${name}" ]]; then
    echo "$(basename "${packed}") is not a packed npm package: it has no name" >&2
    exit 1
  fi
  mkdir -p "node_modules/${name}"
  tar -xzf "${packed}" -C "node_modules/${name}" --strip-components=1
  echo "Added ${name} $(package_field version < "node_modules/${name}/package.json")"
done

if [[ -n "${PACKAGE_VERSION:-}" ]]; then
  node -e 'const fs = require("fs"); const made = JSON.parse(fs.readFileSync("package.json", "utf8")); made.version = process.argv[1]; fs.writeFileSync("package.json", JSON.stringify(made, null, 2) + "\n");' "${PACKAGE_VERSION}"
fi

if [[ -z "${SCRIPTS}" ]]; then
  for script in check build test; do
    if has_script "${script}"; then
      SCRIPTS="${SCRIPTS} ${script}"
    fi
  done
fi

for script in ${SCRIPTS}; do
  if ! has_script "${script}"; then
    echo "package.json has no script named ${script}" >&2
    exit 1
  fi
  echo "--- ${script}"
  pnpm run "${script}"
done

if [[ "${PACK}" == "true" ]]; then
  echo "--- Pack"
  name=$(package_field name < package.json)
  mkdir -p /out/packed
  pnpm pack --out "/out/packed/${name##*/}.tgz"
  echo "Packed /out/packed/${name##*/}.tgz"
fi
