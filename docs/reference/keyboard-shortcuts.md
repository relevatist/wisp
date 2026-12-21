---
title: Keyboard shortcuts
description: Default single-key, chord, and sequence shortcuts in Wisp, plus custom keybindings.json reference.
order: 1
---

Press `?` in Wisp at any time to view the active shortcuts, or press `Cmd+K` to open the command palette.

## Default shortcuts

### Navigation

| Key | Command | Command name |
| --- | --- | --- |
| `j` | Next message | `nextMessage` |
| `k` | Previous message | `previousMessage` |
| `g i` | Go to Inbox | `goToInbox` |
| `/` | Search messages | `focusSearch` |
| `Esc` | Dismiss / clear | `dismiss` |

### Triage

| Key | Command | Command name |
| --- | --- | --- |
| `e` | Archive | `archive` |
| `#` or `Delete` | Trash | `trash` |
| `u` | Toggle read / unread | `toggleRead` |
| `s` | Toggle star | `toggleStar` |
| `v` | Move to folder | `moveToFolder` |

### Writing

| Key | Command | Command name |
| --- | --- | --- |
| `c` | Compose | `compose` |
| `r` | Reply | `reply` |
| `a` | Reply all | `replyAll` |
| `f` | Forward | `forward` |

### App

| Key | Command | Command name |
| --- | --- | --- |
| `Cmd+K` | Command palette | `openCommandPalette` |
| `?` | Keyboard shortcuts | `showCheatsheet` |
| `Cmd+R` | Refresh mail | `refresh` |

## Custom keybindings

Press `?` in Wisp and click **Open Config** to create and open `keybindings.json`.

When running `build/Wisp.app` with macOS App Sandbox, the file lives at:

```text
~/Library/Containers/com.relevatist.wisp/Data/Library/Application Support/Wisp/keybindings.json
```

List only the commands you want to change. A value is either one chord string or a list of chord strings. An empty list unbinds the command.

```json
{
  "archive": ["y", "e"],
  "toggleStar": "cmd+shift+s",
  "trash": []
}
```

### Binding syntax

| Part | Accepted values |
| --- | --- |
| Modifiers | `cmd`, `shift`, `opt`, `ctrl`, joined with `+` |
| Sequences | Separate keys with a space, for example `"g i"` |
| Named keys | `esc`, `delete`, `return`, `tab`, `space`, `up`, `down`, `left`, `right` |

### Command names

`nextMessage`, `previousMessage`, `goToInbox`, `focusSearch`, `archive`, `trash`, `toggleRead`, `toggleStar`, `moveToFolder`, `compose`, `reply`, `replyAll`, `forward`, `openCommandPalette`, `showCheatsheet`, `refresh`, `dismiss`.

### Reloading and errors

- Restart Wisp after editing `keybindings.json`.
- If an override conflicts with a default shortcut, the override wins.
- Invalid entries are skipped and reported in a banner.
