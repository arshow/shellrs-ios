# Changelog

[简体中文](CHANGELOG.zh.md)

Write each version in English and Chinese in the same commit. Use `## [version]` for a build under review. After it reaches the App Store, add ` - YYYY-MM-DD` to both headings. See [the release guide](docs/RELEASE.md).

## [1.1.0]

### Added

- More tools beside the terminal, as in ShellRS on your computer: snippets, command history, tmux, Docker, services, processes, connections, a system monitor and GPU/NPU. On iPhone, open them from Tools at the top of the terminal; in a wide window on iPad, they are to the right of the terminal, with a row of icons to switch.
- Settings › Sidebar tools shows or hides them. Hold and drag one to change the order. GPU/NPU is off until you turn it on.
- Tapping a host that already has a terminal open asks whether to go to it or open a new one.
- “Encoding”, set for a host on your computer and synced, now applies to SFTP here: file names in GBK, Big5, Shift_JIS or EUC-JP show correctly, and those files can be downloaded, renamed and deleted.

### Improved

- Disconnect and Close in a terminal’s menu are now one: Disconnect ends the connection and takes the terminal off the list. A terminal whose connection dropped stays there, to reconnect or close.

### Fixed

- In Terminals, a host’s icon changes to its system’s logo as soon as it first connects, without restarting the app.

## [1.0.2] - 2026-12-17

### Added

- Connect a model provider in Settings › AI assistant to ask questions alongside the terminal. The assistant can inspect terminal output, read files and run commands. You choose which actions need confirmation.
- Track CPU, memory, storage, network traffic and load for Linux hosts on the Status screen. Tap a card for details. No server agent is required.
- Try a connection before saving a host and see why it failed if the server could not be reached or authentication failed.
- Set up sync on a new device by scanning a QR code or pasting a setup code from another device, then entering your sync password.

## [1.0.1] - 2026-11-23

- Published the iOS source code and automated builds with GitHub Actions.

## [1.0] - 2026-11-09

- The first release for iPhone and iPad includes SSH terminals, host management, SFTP transfers and cloud sync.
