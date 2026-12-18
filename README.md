<div align="center">

<img src="docs/assets/agentbar-icon.png" alt="" width="96" height="96">

# AgentBar

**Claude Code and Codex in your Mac’s menu bar.**

See which project needs an answer, what’s still running, and how much Codex quota you’ve used.

[![CI](https://github.com/molodykhvitaliy/agent-monitor/actions/workflows/ci.yml/badge.svg?branch=main)](https://github.com/molodykhvitaliy/agent-monitor/actions/workflows/ci.yml)
[![Latest release](https://img.shields.io/github/v/release/molodykhvitaliy/agent-monitor?display_name=tag&label=release&color=2f81f7)](https://github.com/molodykhvitaliy/agent-monitor/releases/latest)
[![macOS 26+](https://img.shields.io/badge/macOS-26%2B-1b2025?logo=apple&logoColor=white)](#requirements)
[![Swift 6](https://img.shields.io/badge/Swift-6-f05138?logo=swift&logoColor=white)](Package.swift)
[![Apache 2.0](https://img.shields.io/badge/license-Apache%202.0-2f81f7)](LICENSE)

**[Build from source](#build-from-source)** &nbsp; · &nbsp; **[Download DMG](https://github.com/molodykhvitaliy/agent-monitor/releases/latest/download/AgentBar.dmg)** &nbsp; · &nbsp; [Install guide](#install-from-the-dmg) &nbsp; · &nbsp; [Release notes](https://github.com/molodykhvitaliy/agent-monitor/releases/latest)

<sub>macOS 26+ · Apple silicon and Intel · Ad-hoc signed, without Apple notarization</sub>

<br><br>

<img src="docs/assets/screenshots/panel.png" alt="Light mode with Codex waiting for an answer, Claude Code editing a file and two quota windows" width="46%"> &nbsp; <img src="docs/assets/screenshots/panel-dark.png" alt="The same two sessions and usage windows in dark mode" width="46%">

</div>

## What it does

- **Follow each project.** See the current tool, time in state and subagent count. The panel highlights sessions waiting for you.
- **Choose when to hear from an agent.** Set a sound or mute questions, approval requests, blocked sessions, completed turns and errors by provider.
- **Track Codex limits.** See usage, reset times and the last check. Get alerts at configurable thresholds, after a rapid increase or when a usage window renews.
- **Keep your Mac awake** while an agent works. Use Quiet Hours or silence banners while specific apps are in front.

AgentBar uses local hooks. It never approves requests for you or sends network requests to Anthropic or OpenAI. [How it works](#how-it-works)

## Requirements

AgentBar runs on **macOS 26 or later** with Claude Code, Codex or both.
The DMG works on Apple silicon and Intel and requires no build tools.
To build from source, install full Xcode 26 or later and [Homebrew](https://brew.sh).
You don’t need an Apple developer account.

## Install

### Build from source

This is the recommended way to run code you can inspect. From Terminal, run

```bash
git clone https://github.com/molodykhvitaliy/agent-monitor.git
cd agent-monitor
make bootstrap
make install
```

`make bootstrap` installs missing build tools and generates the Xcode project.
`make install` builds the Release app and places it in `/Applications`.
Continue to [first launch](#first-launch).

### Install from the DMG

1. Save [AgentBar.dmg](https://github.com/molodykhvitaliy/agent-monitor/releases/latest/download/AgentBar.dmg) and [AgentBar.dmg.sha256](https://github.com/molodykhvitaliy/agent-monitor/releases/latest/download/AgentBar.dmg.sha256) in a new, empty folder under these exact names. This keeps older downloads out of the check.
2. In the folder containing both files, run `shasum -a 256 -c AgentBar.dmg.sha256`. Continue only if it prints `AgentBar.dmg: OK`. This checks for corruption. It cannot verify the publisher’s identity.
3. Double-click the verified `AgentBar.dmg` in that folder, drag **AgentBar** onto **Applications**, then eject the disk image.

The [release page](https://github.com/molodykhvitaliy/agent-monitor/releases/latest)
also offers the same app as a ZIP with its own checksum.
See [ZIP downloads and quarantine](docs/dev/build.md#quarantine).

> [!IMPORTANT]
> The download is **ad-hoc signed and unnotarized**. If macOS cannot verify
> the developer when you open AgentBar from Applications, use **System Settings →
> Privacy & Security → Open Anyway** only if you trust the download. See
> [Apple’s guidance](https://support.apple.com/en-us/102445). Stop if macOS reports damage or malware.

### First launch

1. Open **AgentBar from Applications**. Its icon appears in the menu bar.
2. Allow notifications when prompted. If you missed the prompt, check **System Settings → Notifications → AgentBar**.
3. Follow the setup steps to connect your agents. In Codex, review the AgentBar hooks in `/hooks` and approve the ones you trust.

Always install before launching. Starting from the disk image or a build
directory can interfere with [notification permission](docs/dev/platform-integration.md#63-the-first-launch-authorisation-trap).

## Updating

Quit AgentBar from its menu bar first. For a DMG update, repeat the
[installation steps](#install-from-the-dmg) and choose **Replace** in Finder.
For a source update, run `git pull --ff-only && make install` in your checkout.
Reopen AgentBar from Applications. The Codex helper keeps the same path across upgrades.

## Settings

### Codex quota alerts

The default rules warn at **80% and 90% used**, flag a rise of **10 percentage
points within 15 minutes**, and report a confirmed window reset. Adjust each rule,
pick a sound or use **Test** in Settings. Click a quota notification to return here.

<img src="docs/assets/screenshots/quota-alerts.png" alt="Quota alerts with individual switches, sound choices, test buttons and editable thresholds" width="880">

AgentBar checks about every ten minutes by default, even with the panel closed.
A reset requires fresh readings on both sides of the boundary. It doesn’t
guarantee that Codex can resume work.

<details>
<summary><strong>Session notifications and sounds</strong></summary>

Preview a banner and choose which events to hear about for each provider.
Use the bundled sounds or add your own `.aiff`, `.wav` or `.caf` files.

<img src="docs/assets/screenshots/notifications.png" alt="Notification preview and controls for each Claude Code and Codex event" width="880">

</details>

<details>
<summary><strong>Troubleshooting missing sessions or notifications</strong></summary>

Open **Settings → Diagnostics**. Check hook trust and notification permission
first. The delivery counters and recent events show whether AgentBar received
and understood the hooks. The example below shows two issues you can resolve in
Codex and System Settings.

<img src="docs/assets/screenshots/diagnostics.png" alt="Example diagnostics with untrusted Codex hooks and notification permission turned off" width="880">

</details>

## Removing it

Settings › **Remove AgentBar** takes the hooks back out of
`~/.claude/settings.json` and `~/.codex/hooks.json`, deletes the Codex helper,
unregisters the login item and removes what AgentBar keeps in Application
Support — backing up each configuration file beside itself first, touching
nothing anyone else put there, and reporting every step separately. Anything it
cannot remove is named with the exact file and what to do about it.

Do this **before** moving the app to the Trash. A deleted app leaves its hooks
behind, and both tools would go on calling an endpoint that no longer answers.

## How it works

AgentBar uses the **documented lifecycle hooks** of both tools. Claude Code posts
events to a loopback endpoint directly; Codex invokes a small compiled helper that
relays them.

```
Claude Code ──[http hook]────────┐
                                 ├──► loopback ingest ──► SessionStore ──► UI
Codex ──[command hook]──► helper ─┘                          │
                                                             ├──► notifications
codex app-server ──[JSON-RPC/stdio]──► quota ────────────────┤
                                                             └──► caffeine
```

It is a strictly additive layer. If AgentBar is not running, has crashed, or is
uninstalled, **both tools behave exactly as if it never existed.**

## Terms of Service

**AgentBar makes no network request to Anthropic or OpenAI. Ever.**

It holds no credentials and originates no provider requests. It receives events
from harnesses the user already runs under their own credentials, and reads local
files those harnesses write.

One consequence is visible in the interface: Codex exposes a documented local
interface for subscription limits, and Claude Code does not. AgentBar shows Codex
limits and states plainly that Claude Code's remaining quota is unavailable. It
does not estimate.

This boundary is enforced in CI, not just documented — see
[docs/dev/tos-boundary.md](docs/dev/tos-boundary.md).

## Development

```bash
make check       # lint, test, ToS scan, generated models — before every commit
make build       # Debug build
make release     # Release build, packaged into dist/
```

The interface is in English. See [the build guide](docs/dev/build.md) for
toolchain and localization details. The [platform reference](docs/dev/platform-integration.md)
records verified behavior for the [pinned agent versions](.github/verified-versions.json).

The Xcode project is generated from `project.yml` and is not committed.

| Document | Contents |
|---|---|
| [CONTRIBUTING.md](CONTRIBUTING.md) | how to build, check and propose a change |
| [SECURITY.md](SECURITY.md) | reporting a vulnerability, and what is in scope |
| [CODE_OF_CONDUCT.md](CODE_OF_CONDUCT.md) | the terms of participation, and who actually reads a report |
| [CLAUDE.md](CLAUDE.md) | project instructions (also `AGENTS.md`) |
| [docs/dev/architecture.md](docs/dev/architecture.md) | module boundaries, domain model |
| [docs/dev/build.md](docs/dev/build.md) | build system, toolchain, bundle layout, distribution |
| [docs/dev/platform-integration.md](docs/dev/platform-integration.md) | verified platform facts |
| [docs/dev/tos-boundary.md](docs/dev/tos-boundary.md) | hard project limits |
| [docs/dev/design-system.md](docs/dev/design-system.md) · [design-spec.md](docs/dev/design-spec.md) | tokens, and every surface and state |
| [docs/adr/](docs/adr/) | architecture decision records |

## Affiliation

AgentBar is an independent project. It is **not affiliated with, endorsed by, or
sponsored by Anthropic or OpenAI.** Claude, Claude Code, OpenAI and Codex are
their respective owners' names, used here only to say accurately which tools
AgentBar observes. The provider marks drawn in the interface are original generic
shapes for exactly this reason — see
[docs/dev/design-system.md](docs/dev/design-system.md).

## License

[Apache License 2.0](LICENSE). © 2026 Vitaliy Molodykh.
