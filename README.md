# Dev Sweep

Dev Sweep is a local Mac utility for reviewing temporary files, app caches, logs, Xcode Derived Data, Node dependencies, local models, emulator images, developer tools, stopped Docker containers, unused images, local volumes and Docker build cache. It runs on macOS 13 or newer. No installer, background service or account is needed.

[Download the latest release](https://github.com/AhmedAliIbrahim/dev-sweep/releases/latest) for Apple silicon and Intel. Extract the universal ZIP to get **Dev Sweep.app**. The binary is ad hoc signed and has no Apple notarization. [macOS may block the downloaded app](https://support.apple.com/en-us/102445).

To build from source with Xcode installed, run `./build.sh` from the repository root. The script creates `build/Dev Sweep.app` and signs it locally for your Mac.

## Start here

1. Double-click **Dev Sweep.app**. The first scan is read-only. Docker Desktop needs to be running to include its storage.
2. Use **Scan settings** to choose project folders and age limits. The project list starts with common development folders that exist on your Mac and eligible projects directly under your home folder. Use **Add folder** to include other locations.
3. Choose **System Cleanup** to expand any of its seven sections. You can select individual items or use **Select all** in an expanded section. Use the folder button to inspect a local item in Finder. Selections stay checked when you switch categories.
4. Click **Review** to see every selection. **Cancel** keeps your files. **Remove permanently** bypasses Trash and runs another scan. Do not quit the app during removal.

For the biggest savings, look at the size column first. Removing a database container that shows 0 B can cost you its configuration without freeing meaningful space.

## Mac storage overview

**All items** shows capacity, usage and free space. The colored sections estimate how much of the used space you can review in each category. Open **Developer storage** to include its optional results. Docker reports space inside its virtual disk, so the actual change in Mac free space can differ.

![Mac storage overview with example data](docs/storage-overview.png)

## Docker images and volumes

Start Docker Desktop, then open **Images** or **Volumes** in the sidebar. Results are sorted by size. Use the search field to find a name, image ID or Compose project. Tick individual rows to see the estimated savings in the footer. That total includes all selections, even ones hidden by search or a category change. **Review** shows the full selection.

![Docker volume selection with example data](docs/docker-volumes.png)

- **Images** shows unused images by repository and tag or short ID. The size column counts [unique data](https://docs.docker.com/reference/cli/docker/system/df/). Shared layers are excluded even when all images sharing them are selected. An image you built locally may be impossible to restore without its source. The app skips parent images and images with multiple tags or digests.
- **Volumes** shows unused local volumes, including anonymous volumes. The size column counts stored data. **Hide empty** filters zero-byte entries. A volume with no attached containers can still contain an entire database. Verify names, make backups and acknowledge permanent data loss before removal.
- Both categories check the full container list, including stopped containers. Keep attached containers in place if they protect data you need. Removing a container may make additional items eligible on the next scan. New candidates are never added to a confirmed removal.
- Image and volume ages show creation time. The age setting for containers and build cache does not apply. Items with the `cleanup.keep=true` label, unsupported drivers or mount options, or unknown sizes are excluded.
- The app refreshes usage and checks identity and references before removal. It requests each [image by ID](https://docs.docker.com/reference/cli/docker/image/rm/) or [volume by name](https://docs.docker.com/reference/cli/docker/volume/rm/) with force disabled. It never bulk-prunes images or volumes. Docker can reuse volume names, so avoid creating or replacing volumes during cleanup.

## Developer storage

Open **Developer storage** in the sidebar to start an optional scan. Large caches can take a minute or more to measure. You can browse other categories while results arrive. Review and rescan become available when the scan finishes.

![Developer storage with model, Android image and Claude VM choices](docs/developer-storage.png)

*Example with synthetic data.*

Expand a section, tick only the items you want to remove, then click **Review**. Nothing is preselected. Models, linked Android images, Claude VM disks and Ruby installations require an additional acknowledgement. Check the impact on your projects first. The sizes shown are estimates, and items can be essential even when idle.

### Ollama models

Start Ollama and rescan. Choose a tag such as `llama3.1:8b`. Back up custom models first. Dev Sweep checks the current user’s Ollama listener at `127.0.0.1:11434`, [installed tags](https://docs.ollama.com/api/tags), [loaded models](https://docs.ollama.com/api/ps), and the manifests in `~/.ollama/models`. A loaded model stays read-only. An offline server or an unsupported store can leave the whole store read-only.

Dev Sweep rechecks each selection and asks [Ollama to delete the tag](https://docs.ollama.com/api/delete). Ollama manages the underlying files. The estimate excludes layers shared with other tags, even if you select all of them. Removing the final tag may free additional space.

### Claude Cowork VM

[Claude Cowork uses a virtual machine](https://support.claude.com/en/articles/10065433-install-claude-desktop). Finish tasks, save any work outside the VM, quit Claude completely and rescan. You can choose the system disk (`rootfs.img`) or its compressed copy (`rootfs.img.zst`) separately in the recognized `~/Library/Application Support/Claude/vm_bundles/claudevm.bundle` layout. The app leaves `sessiondata.img`, profiles, conversations and other bundle files in place. Changes stored only on the removed disk can be lost. Claude may rebuild or download an image, so savings can be temporary.

### Tool versions

- **Gradle distributions** lists validated wrapper downloads in `~/.gradle/wrapper/dists` by version and distribution type. A future build may download a removed distribution again.
- **Ruby versions** lists recognized rbenv installations in `~/.rbenv/versions`. Removing one deletes its installed gems and local changes. The rbenv global version, a visible `RBENV_VERSION` override and busy versions are protected. Before removal, check your projects’ `.ruby-version` files and shells. Dev Sweep cannot detect every project dependency.

### Package caches

**Each checkbox selects one entire cache, including recent downloads.** The age settings for System Cleanup do not apply here. Stop builds and package installations before scanning. You may need a network connection for the next build.

| Item | Location |
| --- | --- |
| npm downloads | `~/.npm/_cacache` |
| npx packages | `~/.npm/_npx` |
| Yarn Classic | `~/Library/Caches/Yarn/v6` |
| Yarn modern | `~/.yarn/berry/cache` |
| Gradle caches | `~/.gradle/caches` |

The app leaves Gradle wrapper distributions and configuration, npm settings, local project dependencies and custom cache locations alone in this category. A busy or unverified cache appears as read-only if its size can be measured. Place a `.devsweep-keep` file inside a cache to exclude it from cleanup.

### Android emulator images

The app checks installed packages under `~/Library/Android/sdk/system-images` against local emulator profiles. It reads `~/.android/avd`, registered profile paths and [Android environment overrides](https://developer.android.com/tools/variables) visible to the running app. A Finder launch may not inherit settings from your shell. Check that you do not need the selected images for profiles outside those locations or for command-line emulators.

Choose a specific API level, tag and CPU architecture. Stop the emulator before scanning. If an image is linked to a device, its row shows the affected profile. **That device will not boot until you reinstall the image.** Dev Sweep checks package metadata and open files and repeats the profile check before removing an image directory. A change to the list of dependent profiles cancels removal. An unreadable or ambiguous profile blocks image cleanup. Emulator profiles, user data and other SDK components stay in place. Use [Android SDK Manager](https://developer.android.com/studio/intro/update) to reinstall an image.

### Read-only measurements

The Docker Desktop disk, current macOS swap, Claude session data and busy or unverified items are excluded from estimates. Use the Docker shortcuts to review **Images**, **Volumes**, **Build cache** and **Containers**. The virtual disk includes data counted by those categories. Dev Sweep never deletes the disk or manages swap. These selected locations cannot reproduce the macOS System Data total.

## System Cleanup

The first scan leaves everything unchecked. Expand a section to review exact paths, ages and estimated sizes. A zero count means no eligible items were found in the accessible locations. The read-only Terminal report also identifies each source.

| Section | Default minimum age | Scope |
| --- | --- | --- |
| /var/tmp | 7 days | Eligible files and folders owned by the current account in `/private/var/tmp`. |
| App caches | 30 days | Individual stale cache directories directly under `~/Library/Caches`. Skips protected names, including `com.apple.*`. |
| Old logs | 30 days | Individual `.log` files, numbered rotations and compressed versions under `~/Library/Logs`. Newer sibling logs and unrelated files stay in place. |
| Xcode Derived Data | 30 days | Generated build, index, log and symbol folders in standard Xcode project directories plus known shared caches in `~/Library/Developer/Xcode/DerivedData`. Project roots, archives and SourcePackages stay in place. |
| ChatGPT, Codex and Claude | 7 days for temp files and 30 days for caches | Three separate sections for app-specific temp entries and recognized cache directories. |

**Scan settings** lets you adjust **All temporary files** separately from **App caches, logs and Xcode data**. The scanner uses modification times. An entire cache or build directory must pass the ownership, age and open-file checks. If one child is recent, the whole directory is skipped. Apps may download cached files again, and Xcode may need to rebuild or reindex. Save any logs you need for troubleshooting before removal.

### Assistant files

- The scanner routes recognizable app names and bundle identifiers in the standard temp folders and `~/Library/Caches` to their own section. Each candidate appears once. Entries named `com.openai.codex` appear under Codex even when the app is branded ChatGPT.
- It also checks the contents of `~/.codex/tmp`, `~/.claude/tmp`, and dedicated `tmp` and `Temp` folders under known assistant app directories in `~/Library/Application Support`. Only specific web caches such as `Cache`, `Code Cache` and `GPUCache` are eligible alongside those temp folders.
- It excludes general app storage, login and session directories, chat histories, project checkouts and `~/.codex/.tmp`, which may contain plugins and marketplace data. Logs under `~/Library/Logs` appear under **Old logs**. The scanner uses names and metadata. Review the paths before confirming.

## Other categories

| Category | Default | How the app decides |
| --- | --- | --- |
| Node modules | 30 days | Looks for a real node_modules directory next to a package.json. Checks the dependency tree, project directory, manifest, common lockfiles, Git index and common source directory timestamps. |
| Temporary files | 7 days | Looks in the macOS per-user temporary folder and /private/tmp. All entries must belong to your account and pass the age checks. Skips symlinks, special files, several system and lock names, and trees with recognized project markers. |
| Containers | 7 days | Uses the exit time of local Docker Desktop containers. Skips containers with automatic restart policies, common Kubernetes infrastructure and the cleanup.keep=true label. |
| Build cache | 7 days | Offers one optional age-based cleanup of the local Docker builder. The estimate only counts unused, unshared entries without dependent layers. Docker applies the age filter again when you confirm. |

Create an empty file named `.devsweep-keep` in a project to exclude it from future scans. The scanner skips common generated folders and hidden directories during project discovery. An older project may still be in use. Check for local edits inside node_modules and make sure you can reinstall dependencies. After removal, use the project's usual package manager to restore them.

## Limits and safeguards

- Local files are checked against open paths visible to your account through lsof. A failed open-file check disables local cleanup. Activity from other accounts or changes during cleanup can still escape detection.
- The app rechecks file metadata and uses directory-relative operations. Links inside package caches, dependency directories, installed Ruby versions, Gradle distributions and generated Xcode directories are removed without following their targets. Other cleanup categories skip symlinked trees. A concurrent change or permissions error can leave a partially removed folder. Review the result and rescan.
- Container removal uses a full container ID after checking the name, state and exit time again. It discards the container's writable layer and configuration. Back up anything stored only there. The app never stops a running container. Only a separate, explicit selection can remove an image or volume.
- Docker operations use only the current user's Docker Desktop socket at `~/.docker/run/docker.sock` and Docker Engine API v1.47. Remote contexts and other runtimes are outside the scan.
- File sizes estimate allocated blocks and exclude multiply linked files. Docker may retain parent layers or reclaim additional cache. Docker and macOS report storage separately, so the change in Mac free space can differ from the estimate. The next build may take longer.
- Run as your normal user. No administrator privileges are required. No cleanup runs on a schedule.

## Terminal preview

In the folder containing the app, run the following to print a read-only report with default age limits and project roots. Saved GUI settings apply only to the GUI.

```sh
"./Dev Sweep.app/Contents/MacOS/DevSweep" --scan
```

Add `--developer` to include the optional developer storage scan.

```sh
"./Dev Sweep.app/Contents/MacOS/DevSweep" --scan --developer
```

## Build and test

The repository includes Swift and SwiftUI code, a small icon generator and shell scripts. With the Xcode toolchain installed, run these commands from the repository root.

```sh
./test.sh
./build.sh
open "./build/Dev Sweep.app"
```

Tests use temporary fixtures under the build folder and simulated Ollama and Docker APIs. The build script creates and locally signs the app for the build machine's architecture. All build products go under `build/` unless you set BUILD_DIR to an absolute path.

Docker documents its [build cache age filter](https://docs.docker.com/reference/cli/docker/buildx/prune/) and [container removal options](https://docs.docker.com/reference/cli/docker/container/rm/).

## Publishing a release

1. Update the short version and build number in `Info.plist`. Add `releases/vX.Y.Z.md` and commit the release changes.
2. Run `./release.sh` on macOS from a clean Git checkout. It tests the committed sources, builds both architectures, verifies the extracted app signature, and writes a universal ZIP and SHA-256 file under `build/releases/`.
3. To publish, push the release commit to `main` and verify its checks. With GitHub CLI authenticated, run `./release.sh --publish`. This rebuilds and publishes the release for that exact commit after confirming the remote branch and checking for an existing tag.

To check a downloaded ZIP, place its checksum file alongside it and run `shasum -a 256 -c DevSweep-X.Y.Z-macOS-universal.zip.sha256` with the corresponding version.
