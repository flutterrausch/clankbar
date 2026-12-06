# ClankBar

A tiny macOS menu bar app that shows your Claude 5-hour and weekly limits for **the account the Claude desktop app is signed into**.

<img src="docs/screenshot.png" width="346" alt="ClankBar dropdown showing the Session and Weekly limits of the active account and a dimmed second account">

## Why it exists

**Multiple accounts.** If you switch between Claude accounts in the desktop app, for example a personal and a work account, you want to see the limits of whichever account you're on at the moment.

**Most usage trackers are built for Claude Code, not the desktop app.** Tools like CodexBar and OpenUsage get their Claude login from Claude Code or your browser. They don't see which account the desktop app is signed into, so after you switch accounts there they keep showing the old one.

ClankBar reads the desktop app's own claude.ai session, fresh on every refresh, so it follows your account switches.

**The CLI may bill a different account.** Claude Code in a terminal, and tools that run it like t3code, use the Claude Code CLI's own login, not the desktop app's. Switching accounts in the desktop app doesn't change it. So while the desktop app shows one account, the CLI can quietly use up another one's limits. ClankBar shows that account live too.

## What it shows

- **Menu bar:** two stacked bars showing what's left, session on top and week below (like CodexBar).

  <img src="docs/menubar.png" width="116" alt="ClankBar menu bar icon: two stacked bars between other menu bar items">

- **Dropdown:** a bar for each limit with a pace marker, % left, reset time, whether you're ahead or behind an even pace, and a "Runs out in …" warning when you're on track to hit the limit early.
- **Claude Code's account:** when the Claude Code CLI is logged into a different account than the desktop app, that account is shown below with current numbers, marked "Claude Code · Updated …". This works while the CLI's login is fresh, which it is while the CLI or t3code is in use.
- **Other accounts:** every other account ClankBar has seen is shown dimmed, marked "Last seen …" with the numbers from that time. A window whose reset time has passed since then shows as "Unknown", because something else may have used it after the reset. ClankBar only stores those numbers, never logins.
- **Fake Accounts:** a dropdown option that shows placeholder names and addresses instead of the real ones, for screenshots. It only changes what's displayed.

## Switching accounts

The Claude desktop app has no account switcher, so you log out and back in:

1. In the Claude desktop app, click your name at the bottom left and choose **Log out**.
2. Sign in with the other account.

ClankBar picks up the new account on its next refresh, within 2 minutes. To see it right away, click **Refresh** in the dropdown. The previous account moves to the dimmed list below.

## Build

```bash
bash build.sh
```

You need macOS 14 or later and Swift, from either Xcode or Apple's free Command Line Tools. You probably have one of them already, for example because Homebrew installs the Command Line Tools. If not, run `xcode-select --install`.

The script builds `ClankBar.app` for your Mac (Apple silicon or Intel) and installs it to `/Applications`. The app has no dependencies, updater or analytics.

The script signs with your "Apple Development" certificate if you have one (from Xcode), else ad hoc. Gatekeeper doesn't block either, because macOS only checks apps downloaded from the internet. The first time ClankBar reads `Claude Safe Storage`, macOS asks whether to allow access to that Keychain item. Choose **Always Allow**. With ad-hoc signing every rebuild counts as a new app, so macOS (and a firewall like LuLu) may ask again after each one.

## How it works and caveats

- The app reads the Claude desktop app's cookie database and decrypts it with the `Claude Safe Storage` Keychain item. It then calls claude.ai's usage endpoint, the same one behind the usage page in Claude's settings. It does this every 2 minutes, and again each time you open the dropdown (turn off **Refresh on Open** in the dropdown to skip that).
- The session cookie stays in memory and is only ever sent to claude.ai.
- It also reads the Claude Code CLI's login from the `Claude Code-credentials` Keychain item, read-only: it never stores, renews or changes it, and skips it once it has expired. The token is only ever sent to api.anthropic.com, to Claude Code's own usage endpoint (the one behind `/usage`), at most every 90 seconds.
- To bill t3code and the CLI to a different account, log the CLI in to it: run `claude`, then `/login`.
- The usage endpoints are undocumented and may change or break at any time.
- Claude's consumer terms restrict automated access, and Anthropic doesn't let third-party apps collect Claude logins. ClankBar only reads the logins already on your Mac, for read-only usage checks, and never stores them. That's low-risk, but use it at your own discretion.
- Not affiliated with Anthropic.

## License

MIT, see [LICENSE](LICENSE).
