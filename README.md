# FloatingChat

A menu-bar app that opens a floating chat panel for **Claude** or **Codex**, through their local CLIs (no API keys). Each question can include one screenshot of the screen or of a window you pick.

## Build and install

```bash
bash scripts/bundle.sh
rm -rf /Applications/FloatingChat.app && cp -R build/FloatingChat.app /Applications/ && open /Applications/FloatingChat.app
```

You need the `claude` CLI (signed in with `claude auth login`) and/or the `codex` CLI.

## First run

macOS asks for **Screen Recording** the first time the app takes a screenshot. Allow it in System Settings › Privacy & Security › Screen Recording, then relaunch the app. `scripts/bundle.sh` signs with the local certificate "FloatingChat Local Signing" (in your login keychain), so the permission survives rebuilds. Without that certificate it falls back to ad-hoc signing, and then every rebuild resets the permission.

## Using it

- Click the ✦ menu-bar icon or press **⌥Space** to show or hide the panel. Right-click the icon for New Chat, Recent Chats, Capture Target, Provider, Send Screen With Questions, and Quit.
- **Chips:** the model chip picks the provider and model (including Custom…). The screen chip picks Entire Screen or a window. The eye button turns screen context on or off.
- **Chats and projects:** the sidebar button opens chat history. A project is a folder: chats in it run the CLI inside that folder.
- **Shortcuts:**
  - ↩ send, ⇧↩ newline
  - Esc closes the sidebar, then collapses, then hides
  - ⌘N new chat, ⌘K focus input, ⌘. stop, ⌘⇧E switch between bar and full chat
- Data is stored in `~/Library/Application Support/FloatingChat/`.

## Test hook (development only)

`defaults write com.floatingchat.app testHooks -bool YES` turns on the hook. It accepts commands sent as distributed notifications named `com.floatingchat.test` (see the bottom of `App.swift`). Results are logged under the subsystem `com.floatingchat`, category `test`. Turn it off with `defaults delete com.floatingchat.app testHooks`.
