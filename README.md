<div align="center">

<img src="docs/logo.png" width="128" alt="MacLock logo">

# MacLock

**The i3lock experience, on macOS.**<br>
A themeable screen locker with Touch ID. Your apps keep running behind it, and if anything goes wrong it falls back to Apple's own lock screen.

![macOS 14+](docs/badges/macos.svg)
![Universal](docs/badges/universal.svg)
![Swift](docs/badges/swift.svg)
![Touch ID](docs/badges/touchid.svg)
![License MIT](docs/badges/license.svg)

<a href="https://github.com/0xabde1/MacLock/releases/latest/download/MacLock.zip"><b>⬇ Download MacLock</b></a> · macOS 14+ · universal

<img src="docs/demo-black.gif" width="640" alt="MacLock: the classic i3lock indicator while typing, verifying, wrong password">

</div>

---

## Why MacLock?

On Linux, `i3lock` gives you a lock screen you can make your own. macOS has nothing like it. The system lock screen can't be themed, and most third-party "lock" apps are just a window on top that a keyboard shortcut can get around.

MacLock is a real locker:

- **It actually locks.** Input is captured below every other app, and the Dock, Cmd+Tab and Force Quit are disabled.
- **You can style it.** Pick a blurred screenshot, a color, a gradient, an image or an animated GIF, and set your own colors and font.
- **It fails safe.** A crash, a missing permission or sleep hands control to Apple's native lock.
- **It's small.** One Swift file and one config file, no dependencies, no network.

| | macOS lock screen | "Overlay" lock apps | **MacLock** |
|---|:---:|:---:|:---:|
| Themeable | ✗ | ✓ | **✓** |
| Session keeps running (downloads, music, builds) | ✓ | ✓ | **✓** |
| Blocks Cmd+Tab, Force Quit, global hotkeys | ✓ | usually not | **✓** |
| Touch ID | ✓ | rarely | **✓** |
| Safe if the app crashes | n/a | ✗ (unlocked) | **✓ (native lock)** |

## Download

1. Download **[MacLock.zip](https://github.com/0xabde1/MacLock/releases/latest/download/MacLock.zip)** from the [latest release](https://github.com/0xabde1/MacLock/releases/latest) and unzip it.
2. Move `MacLock.app` to `/Applications` or `~/Applications`.
3. MacLock isn't notarized by Apple, so macOS blocks the first launch. Allow it once:
   ```sh
   xattr -dr com.apple.quarantine /Applications/MacLock.app
   ```
   (or right-click the app → **Open** → **Open**).
4. Grant permissions and lock:
   ```sh
   open -a MacLock --args --setup   # grant Accessibility when asked
   open -a MacLock                  # lock 🔒
   ```

Optional command-line shortcut: `ln -s /Applications/MacLock.app/Contents/MacOS/maclock /usr/local/bin/maclock`.

## Build from source

```sh
git clone https://github.com/0xabde1/MacLock && cd MacLock
scripts/make-signing-cert.sh     # once: keeps permissions across rebuilds
./build.sh                       # → ~/Applications/MacLock.app
open -a MacLock --args --setup   # grant Accessibility when asked
open -a MacLock                  # lock 🔒
```

Requires macOS 14+ and the Xcode Command Line Tools (`xcode-select --install`).

## Looks

Out of the box, MacLock looks like i3lock: a plain black screen, and nothing else until you start typing. Make it your own with two settings, `ui` and `style`:

<img src="docs/gallery-v3.png" alt="default i3lock look, clock UI with gradient background, image background">

| `ui` | Indicator |
|---|---|
| `minimal` *(default)* | the classic i3lock ring. It appears only while you type: green highlights per key, blue *verifying…*, red *wrong!* |
| `clock` | an always-on ring with clock and date, your `accent` color, a Touch ID icon and an optional `label` |

| `style` | Background | Notes |
|---|---|---|
| `color` *(default)* | solid `background` color (black by default) | |
| `blur` | your screen, blurred | needs Screen Recording; plain color otherwise |
| `pixel` | your screen, pixelated | needs Screen Recording |
| `image` | any image (`image = ~/Pictures/lock.png`) | scaled to fill |
| `gif` | animated GIF banner (`gif = ~/banner.gif`) | pixel-sharp, ring below it |
| `gradient` | diagonal gradient from `background` toward `accent` | |

## Features

- 🖥 **Every display, every Space**, at the lock-screen window layer. A newly plugged-in display is covered before the old windows come down.
- ⌨️ **Input captured** by a HID event tap, so window managers (AeroSpace, yabai…) and global hotkeys stay quiet.
- 🔑 **Your login password**, checked by macOS (OpenDirectory). It is never stored.
- 👆 **Touch ID** works alongside the password. A finger that isn't recognized shows *wrong!*; with `ui = clock`, a fingerprint icon shows *listening*, *not recognized* or *accepted*.
- ⭕ **The i3lock indicator**: segments light up as you type, blue while verifying, red on a wrong password, and Caps Lock is flagged.
- 🛑 **Brute-force cooldown**: 10 tries, then a 60 s wait.
- 🤫 **Siri frozen** while locked, resumed on unlock.
- 💤 **Sleep-aware**: puts Apple's lock up before sleep, so you type your password once. It never causes sleep and never blocks it.

## Usage

Lock with `open -a MacLock`. Going through `open` matters: macOS checks the app's permissions instead of your terminal's. Bind it to a key:

<details open>
<summary><b>AeroSpace</b></summary>

```toml
# ~/.aerospace.toml, [mode.main.binding]
alt-shift-x = 'exec-and-forget open -a MacLock'
```
</details>

<details>
<summary><b>skhd</b></summary>

```sh
# ~/.skhdrc
alt + shift - x : open -a MacLock
```
</details>

<details>
<summary><b>Hammerspoon</b></summary>

```lua
hs.hotkey.bind({"alt", "shift"}, "x", function() hs.execute("open -a MacLock") end)
```
</details>

<details>
<summary><b>Raycast / Shortcuts / Alfred</b></summary>

Create a script or "Open App" action that runs `open -a MacLock`, then give it a hotkey.
</details>

**While locked:** type your password and press <kbd>Return</kbd>, or touch the sensor. <kbd>Backspace</kbd> deletes a character, <kbd>Esc</kbd> or <kbd>Ctrl</kbd>+<kbd>U</kbd> clears the input.

## Configuration

`~/.config/maclock/config` uses `key = value` lines with `#` comments. Command-line flags override it.

```ini
# the classic look needs no config at all; for example:
ui = clock
style = blur
background = #16161e
accent = #a6e3a1
label = $USER
```

| Key | Default | Description |
|---|---|---|
| `ui` | `minimal` | `minimal` (i3lock indicator) · `clock` (clock, date, Touch ID icon) |
| `style` | `color` | `color` · `blur` · `pixel` · `image` · `gif` · `gradient` |
| `image` | – | image path (sets `style = image`) |
| `gif` | – | GIF path (sets `style = gif`) |
| `gif_background` | – | image drawn behind the GIF, scaled to fill (use a GIF with a transparent background) |
| `gif_layout` | `banner` | `banner`: GIF in the upper half, ring below · `center`: GIF in the middle with the ring around it, clock at the top, Touch ID at the bottom |
| `background` | `#000000` | background color (indicator text turns black on light colors) |
| `accent` | `#e6e6e6` | ring and text color (`ui = clock`) |
| `verify_color` | blue | ring while the password is checked |
| `wrong_color` | red | ring and text on a wrong password |
| `warn_color` | orange | cooldown, backspace highlight, Caps Lock |
| `label` | *(none)* | text under the ring; `$USER` for your login name (`ui = clock`) |
| `font` | `Menlo` | any installed font (`ui = clock`) |
| `touch_id` | `true` | unlock with Touch ID as well |
| `max_attempts` | `10` | wrong passwords before the cooldown |
| `cooldown_seconds` | `60` | length of the cooldown |
| `hybrid_minutes` | `30` | hand off to Apple's lock after N minutes (`0` = never) |
| `freeze_siri` | `true` | freeze Siri while locked |

<details>
<summary><b>Command-line flags</b></summary>

| Flag | |
|---|---|
| `--ui`, `--style`, `--image`, `--gif`, `--gif-layout`, `--color`, `--accent`, `--label`, `--hybrid-minutes` | same as the config keys |
| `--no-touch-id` | password only |
| `--config FILE` | use another config file |
| `--setup` | request permissions |
| `--test [--test-seconds N]` | dry run: no kiosk mode, no input capture, unlocks on its own |
| `--preview out.png [--preview-state …]` | render a screenshot without locking (`idle`, `typing`, `verify`, `wrong`, `cooldown`, `touchid`, `touchid-ok`) |
</details>

## Security model

MacLock follows the i3lock model: **your session stays unlocked underneath**, so downloads, music and builds keep going. Everything around that is designed to fail safe:

| If… | MacLock… |
|---|---|
| it crashes or is killed | a guardian process triggers **Apple's native lock** |
| Accessibility is missing, or input can't be captured | uses **Apple's native lock** instead |
| the Mac goes to sleep (lid closed) | puts Apple's lock up first, then quits |
| Apple's lock appears for any reason (FileVault, <kbd>Ctrl</kbd>+<kbd>Cmd</kbd>+<kbd>Q</kbd>…) | quits, so you never type your password twice |
| `hybrid_minutes` pass | hands off to Apple's lock |
| someone guesses passwords | 10 tries per minute; with the 30-minute handoff, that's about 300 guesses at most |

**Known limits** (most also apply to i3lock):

- Someone who already has a shell on your Mac (SSH) can kill MacLock.
- Universal Control or Screen Sharing from *your own* devices may get input past the lock.
- Voice Control, if you turn it on, isn't frozen the way Siri is.
- MacLock is for everyday use. For long absences in public places, use Apple's lock (<kbd>Ctrl</kbd>+<kbd>Cmd</kbd>+<kbd>Q</kbd>).

## Troubleshooting

<details>
<summary><b>The shortcut shows Apple's lock screen instead of MacLock</b></summary>

That is the fail-safe: MacLock doesn't have the Accessibility permission. Open **System Settings → Privacy & Security → Accessibility** and enable MacLock. If it is already on, remove it with **−** and run `open -a MacLock --args --setup` again.
</details>

<details>
<summary><b>The permission disappears after every rebuild</b></summary>

The app is ad-hoc signed. Run `scripts/make-signing-cert.sh` once, rebuild, and grant the permission one last time. It creates a local signing identity (`maclock-local`) in your login keychain, so macOS sees every rebuild as the same app.
</details>

<details>
<summary><b>Touch ID doesn't respond</b></summary>

With `ui = clock`, check that the fingerprint icon shows under the ring. If it doesn't, Touch ID is unavailable (lid closed, locked out after failed attempts, or no fingers enrolled) and the password still works. Details are in `~/Library/Logs/maclock.log`.
</details>

<details>
<summary><b>The background is a plain color instead of my blurred screen</b></summary>

`blur` and `pixel` need **Screen Recording** permission for MacLock.
</details>

## How it works

All the code is in one file, `Sources/main.swift`, built into a small agent app with no Dock icon:

1. **Shield**: borderless `NSWindow`s at `CGShieldingWindowLevel()` on every screen, joining all Spaces.
2. **Kiosk**: `NSApp.presentationOptions` disables process switching, Force Quit, the Dock and the menu bar.
3. **Input**: a `CGEvent` tap at the HID level swallows keys and clicks and feeds the password buffer.
4. **Auth**: `ODRecord.verifyPassword` checks the password while `LAContext` listens for Touch ID.
5. **Guardian**: a child process (`maclock --guard`) waits on a pipe. If it closes without an `OK`, it calls the native lock (`SACLockScreenImmediate`).
6. **Power**: `IORegisterForSystemPower` puts the native lock up before sleep, without ever vetoing sleep.

## Uninstall

```sh
rm -rf ~/Applications/MacLock.app ~/.local/bin/maclock ~/.config/maclock ~/Library/Logs/maclock.log
tccutil reset All dev.0xabde1.maclock
security delete-identity -c maclock-local   # if you created it
```

## Contributing

Issues and pull requests are welcome. Before opening a PR, run `./build.sh` and test with `maclock --test`, and describe any security impact.

## License

[MIT](LICENSE) © 0xabde1

<sub>Mac and macOS are trademarks of Apple Inc., registered in the U.S. and other countries and regions. MacLock is an independent project and is not affiliated with, endorsed or sponsored by Apple.</sub>
