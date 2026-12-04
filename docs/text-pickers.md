# Clipboard history and emoji picker

`regolith-wm-text-pickers` adds a clipboard history and an emoji picker to the
i3 and sway sessions. Both are picked through ilia's text list. Nothing of it is
installed by default; to use it:

```
sudo apt install regolith-wm-text-pickers
```

then reload the window manager (or log out and in again).

## Keys

| Key | Does | Xresource |
|---|---|---|
| Super+Ctrl+v | pick an entry of the clipboard history and put it back on the clipboard | `wm.binding.clipboard.history` |
| Super+Ctrl+Shift+v | delete an entry from the history | `wm.binding.clipboard.delete` |
| Super+Ctrl+Shift+Delete | clear the history, after a confirmation row | `wm.binding.clipboard.clear` |
| Super+Ctrl+e | pick an emoji and put it on the clipboard | `wm.binding.emoji` |

Each Xresource names the key pressed with Super, for example
`wm.binding.emoji: Ctrl+period` in `~/.config/regolith3/Xresources`. The pickers
use the look's ilia stylesheet (`ilia.stylesheet`), like the other ilia keys.

## What is recorded

rwm's `clipboard` module records every copy to the clipboard: text, and images
offered as PNG. The primary selection (selected text), empty copies, other
formats and copies that password managers mark as secret are not recorded. When
the application that made a copy exits, rwm keeps the clipboard content
available. The history is shared by the i3 and sway sessions and lives in
`~/.local/state/regolith/clipboard/`; deleting or clearing entries removes their
files.

The history keeps the newest 100 entries. To keep another number, create
`~/.config/regolith/rwm/conf.d/90-clipboard.toml` with:

```toml
[clipboard]
history_size = 200
```

and reload the window manager.

## Switching it off

Remove the package (`sudo apt remove regolith-wm-text-pickers`). To switch it
off for one user only, create an empty file named `83_text_pickers` in
`~/.config/regolith3/common-wm/config.d/`, which removes the keys and stops the
recording.

## Without the package

The module and the pickers are part of `rwm`. Users who prefer other keys can
switch the module on with a drop-in like the one above with `enabled = true`
and bind `rwm clipboard pick|delete|clear` and `rwm emoji` themselves; see
rwm's README.
