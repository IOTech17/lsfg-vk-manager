# lsfg-vk-manager

A single Bash script to **install, auto-update and cleanly uninstall
[lsfg-vk](https://lsfg-vk.dev)** — Lossless Scaling Frame Generation on Linux —
for the current user, without root and on any distribution.

- **No root, no package manager**: everything goes into `~/.local`.
- **Verified install**: the pinned release is checked against its sha256.
- **Clean uninstall**: every file and directory it creates is recorded in a manifest,
  so `uninstall` puts your home directory back exactly as it was (config and cache
  created by lsfg-vk included, unless they already existed before).
- **Automatic updates** (optional): a daily systemd user timer installs new stable
  releases of the same major version, keeps your config, postpones the update while
  a game is using the layer, rolls back if the new version fails its health check or
  rejects your config, and tells you with a desktop notification. A new major
  version (3.0 after 2.x) is only announced: read its release notes, then run `update`.

> This project is not affiliated with lsfg-vk or Lossless Scaling. It only downloads
> the official builds from `builds.lsfg-vk.dev`; it does not redistribute them.
> lsfg-vk is licensed under CC BY-NC-ND 4.0 by its author.

## Requirements

- Linux with a Vulkan driver (tested on Mesa RADV — Radeon 780M — and ANV — Intel Arc B390).
- **Lossless Scaling owned on Steam** and installed, switched to the **`lsfg-vk` beta branch**
  (Steam → Lossless Scaling → Properties → Betas → `lsfg-vk`). This branch provides
  `lsfg-vk.dll`, which lsfg-vk 2.x needs.
- **Native Steam** (distro package or Valve's installer). The Flatpak and Snap versions
  run games in a sandbox that does not see layers installed in `~/.local`.
- `bash`, `curl`, `tar`, `xz`, `sha256sum`, `install`, `stat` (GNU coreutils).
- Optional: `systemd` user session (automatic updates), `notify-send` (notifications),
  Qt 6 with Qt Quick (for the `lsfg-vk-ui` configuration app).

The script looks for Lossless Scaling in every Steam library listed in
`libraryfolders.vdf`, so games on other drives are found too.

## Usage

```sh
git clone https://github.com/IOTech17/lsfg-vk-manager.git
cd lsfg-vk-manager
./lsfg-vk-manager.sh install        # install + enable daily automatic updates
./lsfg-vk-manager.sh status         # installed vs latest version, health check, timer
./lsfg-vk-manager.sh update         # check and update now
./lsfg-vk-manager.sh auto-update off   # or: on
./lsfg-vk-manager.sh uninstall      # remove everything this script created
```

Use `install --no-auto-update` if you do not want the timer.
The timer runs a copy of the script; after a `git pull`, run `./lsfg-vk-manager.sh update`
once so the timer uses the new version.
Update history: `journalctl --user -u lsfg-vk-update`.

## Configuring games

Open **Configure lsfg-vk** from your application menu (or run `lsfg-vk-ui`) and add a
profile per game, matched by its Windows executable name, Linux binary name or Steam
App ID. No launch option is needed: the Vulkan layer activates only for matching games.
Profiles live in `~/.config/lsfg-vk/conf.toml`; see [`examples/conf.toml`](examples/conf.toml).
Check the file with `lsfg-vk-cli validate`.

Tips:

- Cap the game's frame rate to **half your refresh rate** (30 on a 60 Hz screen, 60 on
  120 Hz) and use multiplier 2. A stable base gives the best result.
- Since 2.1.0 the default model prefers **LSFG 4.0**, which is heavier than 3.1 and
  ignores `performance_mode`. On integrated GPUs, start with `model = "lsfg-3.1"` and
  `performance_mode = true`; try the default model if the base frame rate stays stable.
- Measure the cost on your GPU:
  `lsfg-vk-cli benchmark -d "<Lossless Scaling folder>/lsfg-vk.dll" -w 1920 -h 1080 -m 2`
  (note: `-d` takes `lsfg-vk.dll`, not `Lossless.dll`; add `-l 0` for LSFG 3.1,
  `-l 1` for LSFG 4.0).
- HDR games: set `color_space = "scrgb"` and `transfer_function = "linear"` in the
  profile (see the [HDR docs](https://lsfg-vk.dev/docs/configuration/hdr/)).
- MangoHud shows the game's **base** frame rate, not the generated output. That is
  expected. An example compact overlay is in [`examples/MangoHud.conf`](examples/MangoHud.conf).
- Upscaling and frame generation combine well: Proton's `WINE_FULLSCREEN_FSR=1`
  (Proton-GE, exclusive fullscreen at a lower resolution) raises the base frame rate.

**Do not use it in games with anti-cheat** (Easy Anti-Cheat, BattlEye, ACE…): the layer
is loaded into the game process.

## How it works

| What | Where |
|---|---|
| lsfg-vk binaries, layer, desktop entry, icon | `~/.local/{bin,lib,share}` |
| Manifest (files, created dirs, version) | `~/.local/share/lsfg-vk-installer/` |
| Update service and timer | `~/.config/systemd/user/lsfg-vk-update.{service,timer}` |
| Your lsfg-vk config (kept on update, removed on uninstall) | `~/.config/lsfg-vk/` |

The initial install refuses to overwrite any existing file and stops if a system-wide
lsfg-vk (distro package) is present. Updates download the newest **stable** release
(development builds are ignored). The upstream site publishes no checksums for new
releases, so updates rely on HTTPS plus an archive content check and the post-install
health check and a check of your config with the new `lsfg-vk-cli validate`
(with automatic rollback). If the release page changes so that the latest version
can no longer be read, the timer reports it instead of failing silently.

What `uninstall` does not touch: Mesa's shared shader cache (`~/.cache/mesa_shader_cache`),
and the Lossless Scaling beta branch in Steam, which you can switch back to "None" yourself.

## License

[MIT](LICENSE) for this script. lsfg-vk itself is a separate project under its own license.
