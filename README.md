# regolith-wm-config

This repo is for Regolith-specific configuration for supported window managers and compositors

## Optional keys

Some keybindings ship in packages that a default install leaves out. The root
configs only suggest them, so apt does not install them unless asked. To
enable one, install its package and reload the window manager config
(Super+Shift+c) or log in again.

| Package | Keys |
| --- | --- |
| `regolith-wm-display-keys` | Super+Ctrl+d laptop display off/on, Super+Ctrl+equal / Super+Ctrl+minus display scale, Super+p and XF86Display display layout |

```sh
sudo apt install regolith-wm-display-keys
```
