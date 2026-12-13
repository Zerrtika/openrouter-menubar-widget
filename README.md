# OpenRouter Menubar Widget

![macOS 14+](https://img.shields.io/badge/macOS-14%2B-blue)
![Swift 5](https://img.shields.io/badge/Swift-5-orange)
![License: MIT](https://img.shields.io/badge/license-MIT-green.svg)
![Version: 0.0.1](https://img.shields.io/badge/version-0.0.1-lightgrey)

A macOS menu bar app that shows what is left of your [OpenRouter](https://openrouter.ai/) credits. It takes up to five accounts: the menu bar shows the combined balance, and the menu lists each account with its own balance, usage and status.

## Screenshots

<table>
  <tr>
    <td align="center" valign="top" width="45%">
      <a href="screenshots/menu.png"><img src="screenshots/menu.png" alt="Expanded menu with three accounts" width="240" /></a>
    </td>
    <td align="center" valign="top" width="55%">
      <a href="screenshots/settings.png"><img src="screenshots/settings.png" alt="Settings with saved accounts, the add form and the footer" width="330" /></a>
    </td>
  </tr>
  <tr>
    <td colspan="2" align="center">
      <a href="screenshots/menubar.png"><img src="screenshots/menubar.png" alt="Balance in the menu bar" width="300" /></a>
    </td>
  </tr>
</table>

## What it does

- Shows the combined remaining balance in the menu bar, for example `$74.75`.
- Lists every saved account in the menu with its own balance and used/total.
- Refreshes every 1, 5 or 30 minutes. All accounts are fetched at the same time.
- Keeps one API key per account in the macOS Keychain. Account names are stored in UserDefaults; keys are never written to a log or to disk.
- Caps the list at five accounts, which keeps the menu readable.
- Checks GitHub when Settings opens and says whether this build is the latest release.
- Reads `GET https://openrouter.ai/api/v1/credits` once per account with an `Authorization: Bearer` header and uses `total_credits - total_usage` for the balance.
- Builds from one Swift file in a few seconds, with no Xcode project and no third-party packages.
- Menu items: Refresh now, Open Dashboard, the refresh picker, Settings…, Quit, and a "Made by Zerrtika" footer.

## Download

Get version 0.0.1 from the [latest release](https://github.com/Zerrtika/openrouter-menubar-widget/releases/tag/v0.0.1):

1. Download `OpenRouterMenubarWidget-0.0.1.dmg`.
2. Open it and drag **OpenRouter Menubar Widget** into Applications.
3. The app is not notarized, so the first launch needs a right-click on the app and **Open**.
4. Open Settings (⌘,) and add an account with a name and an API key.

## Requirements

- macOS 14 (Sonoma) or later.
- An OpenRouter API key. A normal generation key can get 401 or 403 from the credits endpoint, so you may need a management key from the OpenRouter dashboard.
- Xcode command line tools only if you build from source.

## Build from source

```bash
git clone https://github.com/Zerrtika/openrouter-menubar-widget.git
cd openrouter-menubar-widget
./build.sh
open "dist/OpenRouter Menubar Widget.app"
```

`build.sh` compiles `main.swift` with `swiftc -O`, writes the `Info.plist`, and ad-hoc signs the bundle. The signature gives the Keychain a stable identity for this build, so saved keys keep working across launches without a password prompt. `package.sh` runs the same build and writes a disk image to `dist/`.

The `dist/` folder is gitignored and safe to delete. A local build is not quarantined and opens directly. Release downloads are unsigned, so macOS may block them; right-click and choose Open.

## Settings

Press ⌘, or choose Settings… in the menu.

| Section | What it holds |
| --- | --- |
| Current keys | One outlined card per account: name, Remove, a field for a new key, Save Key, and the account's current status. |
| Add a new key | Name (optional) and API key for one more account. Disabled once five accounts are saved. |
| Refresh Interval | The 1, 5 or 30 minute interval, saved in UserDefaults under `refreshIntervalMinutes`. |
| Keychain access | Grant Keychain Access, for keys that macOS has not released to this copy of the app yet. The button is disabled while every saved key is already readable. |
| Footer | Version, "Made by Zerrtika", a GitHub link, and the update check: `Up to date`, or a link to a newer release. |

Each key is a generic-password item in the Keychain with service `com.zerrtika.openrouter-credits` and account `account-<uuid>`. Items are readable only while the device is unlocked, and only on this device; they are not synced through iCloud. Removing an account deletes its item.

The app asks macOS for saved keys with the password dialog turned off, so a background refresh never stops on a password prompt. If a key shows `Keychain locked`, macOS has not allowed this copy of the app to read that item. Use **Grant Keychain Access** once; the grant stays with that copy of the app. Replacing the app with a different build can ask again, once.

## Status and troubleshooting

When an account has no balance to show, the menu shows one of these instead:

| Status | What it means |
| --- | --- |
| `No key set` | No account is saved. Add one in Settings; that triggers a refresh. |
| `No key` | The account exists but its Keychain item is missing or empty. Save the key again. |
| `Keychain locked` | The item exists but this copy of the app has not been granted access. Use Grant Keychain Access in Settings. |
| `Unauthorized` | OpenRouter returned 401 or 403 for that account. The key may need management permission. |
| `HTTP <code>` | Another HTTP error. The menu shows the code and the detail. |
| `Offline` | The network request failed. The app retries on the next interval or on Refresh now. |
| `Error` | The response could not be decoded, or something else went wrong. |

A failing account does not hide the others. The menu bar total adds up the accounts that answered, and each row keeps its own status.

The usual fixes:

- For 401 or 403, that account's key is wrong, revoked, or lacks management permission. Create a management key in the OpenRouter dashboard, paste it into the account in Settings, and use Refresh now.
- For `Keychain locked`, use Grant Keychain Access, then Refresh now.
- For `Offline`, check the network or proxy. Each request has a 15-second timeout.
- If a balance never changes, check that the key is saved and that the refresh interval has passed. Refresh now forces an update. The timer starts at launch.

## Remove the app

1. Open Settings… and remove each account, or delete the Keychain items for service `com.zerrtika.openrouter-credits` in Keychain Access.
2. Choose Quit in the menu.
3. Delete `OpenRouter Menubar Widget.app` from Applications and remove it from Login Items if you added it.
4. Optionally clear the saved accounts and interval with `defaults delete com.zerrtika.openrouter-credits accounts` and `defaults delete com.zerrtika.openrouter-credits refreshIntervalMinutes`.

## Files

`main.swift` holds the whole app: the Keychain helper, the model and timer, the menu, Settings, the update check, and the logic that keeps the Settings window in front. `icon.png` is the 1024 px artwork and `AppIcon.icns` the icon bundle. `build.sh` builds and signs the bundle, `package.sh` makes the disk image, `.gitignore` excludes `dist/`, and `LICENSE` is MIT.

## Contributing

Issues and pull requests are welcome.

## Support the creator

- Star the project: <https://github.com/Zerrtika/openrouter-menubar-widget>
- Tip me plz :3 [Ko-fi](https://ko-fi.com/zerrtika)

| Crypto | Address |
| :---: | :--- |
| BTC | bc1qu3rzhwv9cmjwnwzvtfha53lkp4euelr6smnqns |
| ETH | 0x6D6102e7182f3a88C9F06825FdAE3528Fd28Adf3 |
| LTC | ltc1qymx5ke9yw8jk4nkhh375lzmgt9pr6638s4duys |
| TRX | TGnjQswh6xAFPc97FXvf11E9sZsY94S9UG |
| SOL | GPXuRM3aM3st3r27LdGosX7wKhceSHNNchQK2HmD15Rf |

## License

MIT. Copyright © 2026 Zerrtika. See [LICENSE](LICENSE).
