# Mattermost X

![readme-cover.jpg](docs/img/readme-cover.jpg)

> A fast, modern Mattermost client for Android, iOS, Web, Linux, macOS, and Windows written in Flutter + Dart

One client for every screen, built for busy Mattermost workdays.

[![CI](https://github.com/ankulikov/mattermost-flutter-client/actions/workflows/ci.yml/badge.svg)](https://github.com/ankulikov/mattermost-flutter-client/actions/workflows/ci.yml)
[![Release builds](https://github.com/ankulikov/mattermost-flutter-client/actions/workflows/release.yml/badge.svg)](https://github.com/ankulikov/mattermost-flutter-client/actions/workflows/release.yml)


## ✨ Primary features

- 📱 One codebase, every screen. The interface adapts to compact, medium,
  and expanded widths instead of treating mobile and desktop as separate apps.
- ⚡ Fast by design. GPU-rendered UI, asynchronous data loading, and
  background work keep the UI isolate free from blocking I/O and heavy tasks.
- 📥 One Inbox. Mentions, direct messages, integration posts, and unread
  followed threads share a single action queue that the official client does
  not provide.
- ⏰ A queue for later. Postpone a message without losing it in the unread
  pile, then finish or remove it when you are ready.
- ✍️ Live Markdown editing. Write in a source-preserving live preview, or
  switch to article mode for a full editor with every formatting control.
- 💬 Select and quote. Select message text and insert it into the composer
  as a properly formatted quote.
- 🔗 Links stay in context. Message permalinks open the right channel or
  thread inside the app. Back returns to the original scroll position, focus,
  and draft.
- 🟢 Everyday status presets. Set meeting, lunch, commute, or vacation
  status in one click, with optional expiration where Mattermost supports it.

## 🧰 Also included

- 🧭 Searchable sidebar for channels, direct messages, and group messages
- 🔎 Message search with channel and author filters
- 😄 Emoji and custom-emoji autocomplete
- 👉 User and user-group mention suggestions
- 👤 User profile cards with authenticated avatars
- 🛰️ Real-time updates for messages, edits, deletions, reactions, and threads
- ⚡️️ Quick context actions for mouse, trackpad, touch, and keyboard workflows
- 🔐 Password and personal access token sign-in, plus SSO on supported native
  platforms, with tokens kept in secure platform storage
- 📎 Retryable uploads, authenticated previews, and original-file downloads
- 🧩 Initial support for legacy interactive messages, including buttons and
  select menus

## 🎬 See it in action

<details>
    <summary>View posts and threads</summary>

![view_channels.gif](docs/img/view_channels.gif)

</details>

<details>
    <summary>Inbox</summary>
    
![inbox.gif](docs/img/inbox.gif)

</details>

<details>
    <summary>Live Markdown editor</summary>

![message_editor.gif](docs/img/message_editor.gif)

</details>

<details>
    <summary>Profile status</summary>

![profile_status.gif](docs/img/profile_status.gif)

</details>

## 🗺️ Backlog

- 🔖 Saved messages ("bookmarks")
- 🤔 Message drafts (started, but not sent yet)
- 🔔 Push notifications
- 🏢 Multiple teams per account
- 🧩 Full cover of interactive messages and dialogs

## 🚧 Out of scope

- 🛡️ System Console: use the stock Mattermost web client for administration.
- 🧱 Third-party apps: products such as Mattermost Boards are not planned.
- 🔌 Plugins: support is TBD.

## 🤝 Contributing

1. 🧰 Install Android Studio and enable its Flutter and Dart plugins. This project
   requires Flutter 3.38 or newer and Dart 3.10 or newer; the constraints live
   in `pubspec.yaml`.
2. 🤖 Follow Flutter's [AI development setup](https://docs.flutter.dev/ai/get-started).
3. 🛠️ Read [AGENTS.md](AGENTS.md) and the relevant
   [feature document](docs/features/readme.md), then implement the change and
   cover it with tests. If you use a coding agent, make sure it uses the
   installed Dart or Flutter skill that matches the task.
4. ✅ Run the checks below, prepare a focused pull request, and explain any new
   runtime dependency.
5. 👀 Submit the pull request and wait for review.

Set up the project:

```sh
flutter pub get
dart run build_runner build
flutter run
```

Before opening a pull request:

```sh
dart format --output=none --set-exit-if-changed lib test tool
dart analyze
flutter analyze
flutter test
```

iOS and macOS builds require macOS and Xcode. Windows builds require Windows.
Android release signing and CI artifacts are covered in the
[release guide](docs/RELEASES.md).

### Linux desktop

Build on Linux with Clang, CMake, Ninja, pkg-config, GTK 3 development files,
libsecret, and WebKitGTK 4.1 development files installed. On Ubuntu/Debian:

```sh
sudo apt-get install clang cmake ninja-build pkg-config libgtk-3-dev libsecret-1-dev libwebkit2gtk-4.1-dev
flutter pub get
flutter run -d linux
```

To create a release bundle, run `flutter build linux --release`. Distribute the
entire `build/linux/<architecture>/release/bundle/` directory, including its
`lib` and `data` directories. Launch the `mattermost_flutter` executable inside
the bundle. Builds target the host CPU architecture.

The desktop needs GTK 3, WebKitGTK 4.1 (2.42 or newer), libsecret, and an unlocked Secret Service provider
(such as GNOME Keyring) in its D-Bus session to store credentials. Password and
personal access token sign-in and SSO are supported. SSO opens a native WebKitGTK
window with a fresh, temporary browser session for each attempt.
Linux bundles are built by branch CI; GitHub Release packaging remains
in the [release guide](docs/RELEASES.md).

Run the real Linux SSO browser tests with
`flutter test integration_test/linux_sso_browser_test.dart -d linux`. They use
local test pages and require a graphical session. For headless environments,
install Xvfb and prefix the command with `xvfb-run -a`.

## 📚 Documentation

- [Architecture and feature guide](docs/features/readme.md)
- [Release builds](docs/RELEASES.md)
- [Instructions for coding agents](AGENTS.md)
