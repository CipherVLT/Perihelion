# Wallpapers

Perihelion's own artwork: every image here goes into the ISO, and `DEFAULT`
names the one new users start with (desktop, login screen, lock screen).
Not covered by this repository's Apache-2.0 license: each image has its own
terms, in `CREDITS`.

To add one:

1. Put it here as `perihelion-<name>.png` (or `.jpg`). Other names are ignored
   by Git.
2. Add its section to `CREDITS`: Title, Artist, License.
3. To make it the default, write its file name into `DEFAULT`.

`scripts/check-credits.sh` checks this. CI and `scripts/build-iso.sh` run it
first, and stop while a credit is missing or still says PLACEHOLDER.

Where the images go, and what reads them (`install_wallpapers` in
`build/lib.sh`):

- `/usr/share/backgrounds/perihelion/`: the images, `CREDITS`, and `default.png`,
  a link to the default. The wallpaper picker (Super+Shift+W) lists this folder.
- `~/.config/perihelion/wallpaper` for new users: `default.png`, which the
  desktop, the theme colors, the lock screen and the desktop cards follow.
- `~/Pictures/Wallpapers/` for new users: a link to each image, for the app
  drawer's Wallpapers tab. The folder is a normal one, since the drawer and
  the picker save downloads there.
- The login screen's background, until a user changes the wallpaper.

`scripts/fetch-wallpapers.sh` adds Kurzgesagt artwork for personal builds. It
is never committed, and an ISO with it must not be published.
