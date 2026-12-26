# Layer Node Pnpm Build

A layer that builds a JavaScript project with pnpm ahead of its Docker build.


## Purpose

A multi-platform image build runs each platform's `RUN` steps on that
platform, and emulates the ones the build machine is not. Nothing a
JavaScript build makes is particular to a platform, so building it once,
natively, before the image build is both faster and enough.

This layer adds a `preDockerPrepare` hook that does that, in
[image-node-pnpm](https://github.com/kube-kaptain/image-node-pnpm), and puts
what was built in each platform's Docker build context. The Dockerfile only
copies it in.

It also keeps three rules in one place:

- **Nothing younger than two weeks is installed.** The builder image sets
  pnpm's minimum release age. pnpm holds to it when writing a lockfile, and
  checks a lockfile against the registry before installing from it.
- **No install scripts are run**, neither the dependencies' nor the
  project's own.
- **The tools are pinned.** Node and pnpm come from the image, not from the
  machine and not from a download at build time.


## Use

Most projects take this through
[layerset-node-pnpm-build](https://github.com/kube-kaptain/layerset-node-pnpm-build),
which pairs it with the usual quality checks. To take it by itself:

```yaml
spec:
  layers:
    - layer-node-pnpm-build:[1.1]
```

Put the package in `src/package`, with its `pnpm-lock.yaml`, and a Dockerfile
in `src/docker`.

The hook then, in the builder:

1. installs what the lockfile names
2. runs the package's `check`, `build` and `test` scripts, each if it has one
3. packs the package, if asked

and copies what `KaptainPM.yaml` asks for into both Docker build contexts.

```yaml
user-data:
  node-pnpm-build:
    # Pack the package and put <package name>.tgz in each build context
    pack: true
    # Or copy something the build made
    copyToContext:
      - from: site
        to: site
```

| Setting              | Default                            | What it is                                                  |
|----------------------|------------------------------------|-------------------------------------------------------------|
| `sourceSubPath`      | `src/package`                      | The folder holding `package.json` and `pnpm-lock.yaml`      |
| `builderImage`       | The version pinned in the hook     | The image-node-pnpm image to build with                     |
| `scripts`            | `check`, `build`, `test` if there  | The `package.json` scripts to run, in order                 |
| `packagesFromImages` | none                               | Packages to add, each a packed file in an image (see below) |
| `pack`               | `false`                            | Pack the package into each build context                    |
| `copyToContext`      | none                               | Files or folders the build made, to copy into each context  |

The build happens in a copy, in `kaptain-out/node-pnpm-build/out/package`,
and is left there to look at.


## Packages From Images

A package that is published as an image and not to a registry can be handed
to the build:

```yaml
user-data:
  node-pnpm-build:
    packagesFromImages:
      - image: ghcr.io/kube-kaptain/dashboard/dashboard-kaptain-ui-components:1.1
        file: /dashboard-kaptain-ui-components.tgz
```

The file is copied out of a container that is made and never started, and
unpacked beside the installed packages under its own name. It is not in the
lockfile. An image made with `pack: true` and a Dockerfile of
`FROM scratch` and one `COPY` is such an image.


## Writing the Lockfile

```bash
kaptain-out/node-pnpm-update-lock.bash
```

Run it by hand, from the repository root, when `package.json` changes or the
dependencies are to be brought up to date. A build puts the script there, so
one build has to have run first. It resolves afresh, in the builder, to the
newest releases that are old enough, and writes
`src/package/pnpm-lock.yaml`. It installs nothing.

It works from `package.json`, `pnpm-workspace.yaml` if there is one, and the
patch files that names under `patchedDependencies`. Nothing else of the
package is given to it.
