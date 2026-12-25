<img src="docs/icon.png" width="112" height="112" alt="Mac Tweaks app icon">

# Mac Tweaks

Small fixes for the parts of macOS that almost work the way you want. One menu bar app, every tweak with its own switch, all of it native Swift with Liquid Glass where it draws anything.

![Mac Tweaks settings](docs/settings.png)

## What it does

### Windows & Tabs
| | |
|---|---|
| **Close what you point at** | Point at something and press ⌘W or ⌘Q (or middle-click, ⌘-middle-click). In Mission Control (macOS 27) and the ⌘Tab switcher, ⌘W hides that app and ⌘Q quits it; on a Dock icon, ⌘W closes its windows. Middle clicks inside apps are left alone. |
| **Animated snapping** | The window shortcuts you set in Rectangle Pro are taken over and glide the window into place. Maximize twice to restore. |
| **Tab overview shortcuts** | In Safari and Finder tab overview, ⌘W or a middle click closes the tab you point at, ⇧-click picks several, ⇧⌘Z brings back ones closed in Safari. |
| **Screenshot toolbar** | The ⇧⌘5 options bar appears where you let go of the drag. |

### Dock
| | |
|---|---|
| **Dock side per display** | The Dock goes to the side you pick for the display your pointer is on (needs a second display; external ones also need the Dock set to hide), also on a display above or below the main one, where macOS never puts a side Dock. |
| **Gap fix** | A hidden Dock that still keeps windows away from its edge (a macOS bug) gets restarted. |

### App Switcher and Launcher
| | |
|---|---|
| **Cursor-following ⌘Tab** | A Liquid Glass switcher on the display your pointer is on; a clicked app comes to that display, while letting go of ⌘ takes the pointer to the app. Hover a tile and press Q to quit, H or W to hide. |
| **Glass Launcher** | ⌥Space (and ⌥⌘E for emoji). Apps, files, emoji, sums and units from one bar; ⌘K for actions. Currency, weather, world time, Wikipedia and search suggestions need **Web answers and suggestions** switched on. |
| **Glass shine on Raycast** | A glass rim and sheen over Raycast's window. |

### Clipboard and Menu Bar
| | |
|---|---|
| **Clipboard history** | ⌥⌘C raises a column of what you copied; click pastes, with optional paste animations. Off until you switch it on. |
| **Hide menu-bar icons** | A chevron hides the icons you pick (the first time, it asks for the Control Center settings folder); the Input menu and Music Recognition can tuck away when idle. |

### Mouse & Keys
| | |
|---|---|
| **Play/pause follows the pointer** | The play/pause key controls the player under the pointer: Spotify, Music, a video or a YouTube tab. |
| **Side buttons** | For mice whose side buttons type ⌘[ and ⌘]: hold back and move to zoom or rotate, hold forward for gestures, press both for Glass Ring (with it off, they send ⌃⌥⌘9 for your own shortcut). |
| **Glass Ring** | Logi's Actions Ring redrawn in Liquid Glass, with your own Logi Options+ actions and folders. Opens with both side buttons, so **Side buttons** must be on. |
| **Microphone key** | F5 cycles the microphone, hold it to pick from a wheel. ⌥F5 cycles the output. On a MacBook the moon (Do Not Disturb) key turns the built-in trackpad off and on, only while another mouse is connected. Off until you switch it on; adds its own key remaps and removes them when off or quit. |

### Sound, Files & Apps
| | |
|---|---|
| **AirPods stay headphones** | Bluetooth headphones are never picked as the microphone, so they keep full stereo quality. |
| **iPhone audio on the Mac** | With the iPhone on a cable, its sound plays through the Mac (and the AirPods connected to it). |
| **Downloads in iCloud Drive** | Downloads is mirrored one way to iCloud Drive/Downloads, to reach it from your phone. A different file with the same name already there goes to Trash first. |
| **App cleanup** | When an app leaves Applications, its leftover files go to the Trash. |
| **Move Finder files into ChatGPT** | ⌘X a file, ⌘V it into ChatGPT or Codex: it is attached and the original goes to Trash (a copy is kept in Application Support/Mac Tweaks). Off until you switch it on. |
| **Playback Mirror** | Keeps Apple Music and Spotify on the same song. Needs Python 3 (Xcode command line tools). Music following Spotify works on its own; Spotify following Music needs a Spotify extension that is **not included**. |
| **No Game Mode rocket** | The menu bar rocket that appears when macOS thinks a game is open goes away. |

### Integrations
| | |
|---|---|
| **Discord activity** | After Effects, Photoshop, Claude or Codex shows as your Discord activity, like a game. Bring your own application IDs. |
| **AltServer Touch ID** | Fills AltServer's Apple Account prompt after Touch ID. The password is sealed to the Secure Enclave and only opens after Touch ID or your Mac password. |
| **Spotify bridge** | Trackpad swipe phases, the song's beat, the sound for [lyric cards](#lyric-card-links) and the Dock position on `127.0.0.1:47821` for Spicetify extensions. Answers only Spotify's own page; websites are refused. |

**On by default:** ⌘W/⌘Q and middle-click in Mission Control (macOS 27), the Dock and the switcher, animated snapping (needs Rectangle Pro), tab overview shortcuts, Safari's Merge All Windows helper, screenshot toolbar placement, the Dock gap fix, play/pause under the pointer, and AirPods staying headphones. Everything else starts switched off. Open **Mac Tweaks Settings…** from the menu bar icon (or open the app again) to choose.

## Install

Needs macOS 26 or later.

### From the release (Apple silicon)

1. Download **Mac-Tweaks-arm64.zip**, unzip it and move **Mac Tweaks** to Applications.
2. Open it once. It is not notarized by Apple, so macOS blocks it: go to System Settings → Privacy & Security and press **Open Anyway**.
3. Allow **Mac Tweaks** under Privacy & Security → Accessibility. For smooth window glides and switcher previews, press **Allow…** on the Windows page of Settings (Screen Recording).

### From source

Needs Xcode (on macOS 27 the command line tools alone cannot build it).

```sh
git clone https://github.com/uonknomew/mac-tweaks.git
cd mac-tweaks
./build.sh --install
```

Then allow **Mac Tweaks** in System Settings → Privacy & Security → Accessibility. For smooth window glides, also use **Allow…** on the Windows page of Settings.

The build is signed ad hoc, so macOS asks for Accessibility again after every rebuild. Set `SIGN_IDENTITY` to your own signing identity to keep it:

```sh
SIGN_IDENTITY="Apple Development: you@example.com (TEAMID)" ./build.sh --install
```

## Settings without a switch

A few things are plain `defaults` keys (domain `com.uonknomew.mactweaks`):

| Key | What it does |
|---|---|
| `HiddenAudioDevices` | Device names to leave out of the microphone picker, e.g. monitor speakers. |
| `switcherHiddenPaths` | Path fragments of helper apps the ⌘Tab switcher should skip. |
| `gestureConfigPath` | Where the gesture button's per-app actions live (default `~/Library/Application Support/Mac Tweaks/gestures.json`). |
| `CursorAppSwitcherWindowPickerEnabled` | `true` shows an app's windows when you pause on it in the ⌘Tab switcher. |
| `searchCenter` | Also a switch on the Windows page: keeps Apple's search panel centred. |
| `menuBarPinSenders` | Bundle IDs of apps allowed to keep their own menu-bar icon visible for a while. |
| `launcherExtraKeywords` | Extra emoji keywords, one `words: emoji` line each, for your own language. |
| `launcherWeatherWords`, `launcherTimeWords`, `launcherPlaceWords` | Your language's words for "weather", "time" and "in". |
| `nativeTabsCloseNames`, `nativeTabsShowTitles`, `nativeTabsExitTitles`, `nativeTabsViewMenu` | Menu and button names when macOS is not in English. |

Logs go to `~/Library/Logs/MacTweaks.log`.

## Lyric card links

[Spotify Tweaks](https://github.com/uonknomew/Spotify-Tweaks-Mac) makes animated lyric cards inside Spotify. With **Spotify bridge** on, Mac Tweaks records the lines you picked, only from Spotify and only while a card is being made (macOS asks once). It listens to the recording on your Mac to find out when each word is sung, so the words light up with the voice; that uses the speech recognition built into macOS and works for languages whose model is already installed. It can also put a card online as a page with sound, so you can send it as a link:

1. Make a public repo on GitHub, for example `your-name/cards`, with any file in it. In its Settings → Pages, publish from the `main` branch.
2. Install the [GitHub command line tool](https://cli.github.com) and sign in with `gh auth login`.
3. In Mac Tweaks Settings, write `your-name/cards` under **Spotify bridge**.

A link is ready about half a minute after you press **Copy link**; most of that passes while your lines are being recorded. The page, the picture, a silent preview and the sound of your lines are public for anyone who has the address. To take a card down, delete its files from the repo. Leave the field empty and nothing goes online.

## Privacy

Clipboard history (when on) is kept unencrypted in `~/Library/Application Support/Clips`, 30 days by default, pinned entries until you remove them; entries an app marks as concealed or temporary are skipped. With **Web answers and suggestions** on, what you type in the launcher goes to Google (suggestions), Wikipedia, [Open-Meteo](https://open-meteo.com/) (weather and places, data under CC BY 4.0) and [frankfurter.dev](https://frankfurter.dev/) (currency). Off, nothing is sent while you type (choosing "Search Google" still opens your browser).

## License

MIT, see [LICENSE](LICENSE). Menu-bar icon hiding builds on [MenuBarHider](https://github.com/happy666End/MenuBarHider) by Saveliy Yudin, MIT, see [Resources/MenuBarHider-LICENSE](Resources/MenuBarHider-LICENSE).
