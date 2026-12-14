# Dev Sweep

Dev Sweep is a local Mac utility for reviewing temporary files, Node dependencies, stopped Docker containers and Docker build cache. It runs on macOS 13 or newer. No installer, background service or account is needed.

To build from source with Xcode installed, run `./build.sh` from the repository root. The script creates `build/Dev Sweep.app` and signs it locally for your Mac.

## Start here

1. Double-click **Dev Sweep.app**. The first scan is read-only. Docker Desktop needs to be running to include its storage.
2. Use **Scan settings** to choose project folders and age limits. The project list starts with common development folders that exist on your Mac and eligible projects directly under your home folder. Use **Add folder** to include other locations.
3. Check individual items. Use the folder button to inspect a local item in Finder. Selections stay checked when you switch categories.
4. Click **Review** to see every selection. **Cancel** keeps your files. **Remove permanently** bypasses Trash and runs another scan. Do not quit the app during removal.

For the biggest savings, look at the size column first. Removing a database container that shows 0 B can cost you its configuration without freeing meaningful space.

## What qualifies

| Category | Default | How the app decides |
| --- | --- | --- |
| Node modules | 30 days | Looks for a real node_modules directory next to a package.json. Checks the dependency tree, project directory, manifest, common lockfiles, Git index and common source directory timestamps. |
| Temporary files | 7 days | Looks in the macOS per-user temporary folder and /private/tmp. All entries must belong to your account and pass the age checks. Skips symlinks, special files, several system and lock names, and trees with recognized project markers. |
| Containers | 7 days | Uses the exit time of local Docker Desktop containers. Skips containers with automatic restart policies, common Kubernetes infrastructure and the cleanup.keep=true label. |
| Build cache | 7 days | Offers one optional age-based cleanup of the local Docker builder. The estimate only counts unused, unshared entries without dependent layers. Docker applies the age filter again when you confirm. |

Create an empty file named `.devsweep-keep` in a project to exclude it from future scans. The scanner skips common generated folders and hidden directories during project discovery. An older project may still be in use. Check for local edits inside node_modules and make sure you can reinstall dependencies. After removal, use the project's usual package manager to restore them.

## Limits and safeguards

- Local files are checked against open paths visible to your account through lsof. A failed open-file check disables local cleanup. Activity from other accounts or changes during cleanup can still escape detection.
- The app rechecks file metadata and uses directory-relative operations. Links inside a dependency directory are removed without following their targets. A concurrent change or permissions error can leave a partially removed folder. Review the result and rescan.
- Container removal uses a full container ID after checking the name, state and exit time again. It discards the container's writable layer and configuration. Back up anything stored only there. The app does not stop running containers, remove Docker volumes or delete images.
- Docker operations use only the current user's Docker Desktop socket at `~/.docker/run/docker.sock` and Docker Engine API v1.47. Remote contexts and other runtimes are outside the scan.
- File sizes estimate allocated blocks and exclude multiply linked files. Docker may retain parent layers or reclaim additional cache. Docker and macOS report storage separately, so the change in Mac free space can differ from the estimate. The next build may take longer.
- Run as your normal user. No administrator privileges are required. No cleanup runs on a schedule.

## Terminal preview

In the folder containing the app, run the following to print a read-only report with default age limits and project roots. Saved GUI settings apply only to the GUI.

```sh
"./Dev Sweep.app/Contents/MacOS/DevSweep" --scan
```

## Build and test

The repository includes Swift and SwiftUI code, a small icon generator and shell scripts. With the Xcode toolchain installed, run these commands from the repository root.

```sh
./test.sh
./build.sh
open "./build/Dev Sweep.app"
```

Tests use temporary fixtures under the build folder and a simulated Docker API. The build script creates and locally signs the app for the build machine's architecture. All build products go under `build/` unless you set BUILD_DIR to an absolute path.

Docker documents its [build cache age filter](https://docs.docker.com/reference/cli/docker/buildx/prune/) and [container removal options](https://docs.docker.com/reference/cli/docker/container/rm/).
