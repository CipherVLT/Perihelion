# Bringing a flavor back

Perihelion builds one flavor, Mango, with Perihelion Shell. Until commit
`b98e669` it also built **Hyprland** and **Niri**, both running the Event
Horizon shell. They were removed because Event Horizon's source repository
is no longer on GitHub, so `build/build-event-horizon.sh` could not fetch its
pinned commit. Restoring either flavor as it was needs that source (or
another shell) first.

## Get the files back

```sh
old=b98e669
git checkout "${old}" -- \
    build/flavor-hyprland.sh build/flavor-niri.sh \
    build/event-horizon.sh build/build-event-horizon.sh build/install-satty.sh \
    build/refs/event-horizon.ref \
    kickstart/flavors/hyprland.ks kickstart/flavors/niri.ks \
    packages/hyprland.txt packages/niri.txt packages/event-horizon.txt \
    system_files/hyprland system_files/niri system_files/event-horizon \
    system_files/common/usr/libexec/perihelion-trash \
    system_files/common/usr/bin/perihelion-drawer \
    system_files/common/usr/share/perihelion/nwg-drawer \
    scripts/build-nwg-drawer.sh
```

## Wire them in again

Compare each file with `git diff b98e669 -- <file>` and add back the parts
for the flavor:

- `.github/workflows/build-iso.yml`: the flavor in the `flavor` input's
  `options` and in the `all)` list; the nwg-drawer cache and build steps.
- `scripts/render-ks.sh`, `scripts/build-iso.sh`, `scripts/test-install.sh`:
  the flavor in the `case` that checks the argument.
- `scripts/check-packages.sh`: `flavors=(...)`, the Hyprland COPR repo,
  `key_pkgs`.
- `scripts/test-install.sh`: the COPR repo block, the flavor's checks
  (launcher bind, nwg-drawer, its `case` branch at the end).
- `build/common-post.sh`: the nwg-drawer block and the chmod list.
- `build/install-strata.sh`: the flavor's `*-portals.conf` in the loop.
- The Hyprland/Niri branches of `perihelion-glass`, `perihelion-keys`,
  `perihelion-power-menu`, `perihelion-wallpaper-picker` and
  `perihelion-doctor`.
- README.md and NOTICE (niri's default config, nwg-drawer, Satty, Event
  Horizon).

Then run `scripts/render-ks.sh <flavor>` and the install rehearsal
(`scripts/test-install.sh <flavor>` in a fedora:45 container) before
pushing.
