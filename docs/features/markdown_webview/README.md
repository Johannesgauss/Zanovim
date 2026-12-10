# Feature: `markdown_webview`

100% offline graphical Markdown preview powered by **GTK3 + WebKit2 4.1**, **Pandoc**, and local **Mermaid**, available in two modes:
- **Standalone GTK WebView (`<leader>mw` / `:MarkdownWebview`):** Interactive window with text selection, clickable links, and live-reload on save.
- **Cached Kitty Graphics Mode (`<leader>mk` / `:MarkdownKitty`):** Renders the exact same WebKit2 output offscreen to a **transparent alpha-channel PNG** cached in RAM (`/dev/shm/md_webview_cache_<uid>/`), pre-warmed asynchronously on `BufReadPost` / `BufWritePost`. Keeps the decoded image in Kitty GPU memory (`d=i` hide / `a=p` show) for **zero-delay repeat toggles**, stays in Neovim Normal mode so all `<leader>` bindings work natively, and dynamically resizes/repositions when splits or NvimTree change.

## Feature Toggle (`features.conf`)

```ini
markdown_webview = true
```

Set `markdown_webview = false` in `features.conf` to completely disable the module, command, autocmd, and keybinding.

## Files

| File | Role |
| :--- | :--- |
| `scripts/md_webview.py` | Offline GTK3/WebKit2 previewer (`--mode gtk` standalone window, `--mode kitty` transparent RAM-cached Kitty Graphics Protocol viewer, `--snapshot-only` pre-warmer) |
| `lua/modules/markdown_webview.lua` | Neovim module managing GTK/Kitty sessions, `:MarkdownWebview`, `:MarkdownKitty`, live window bounds (`/dev/shm/md_kitty_pos_*`), pre-warming, and `VimLeavePre` cleanup |
| `features.conf` & `lua/core/features.lua` | Feature flag definition (`markdown_webview = true`) |
| `shortcuts.conf` & `lua/core/keymaps.lua` | Keymap bindings (`<leader>mw`, `<leader>mk`) and optional prefix gating |

## Usage

- **Standalone GTK WebView:** `<leader>mw` (configured in `shortcuts.conf`) or `:MarkdownWebview [file]`
- **Instant Kitty Graphics View (RAM-cached PNG):** `<leader>mk` or `:MarkdownKitty [file]`
- **Live reload, GPU persistence & cache pre-warm:**
  - In GTK mode, saving the file updates the DOM in-place while preserving scroll position.
  - In Kitty mode, `BufReadPost` and `BufWritePost` asynchronously pre-warm `/dev/shm` snapshots; toggling off deletes only the Kitty placement (`d=i`) so re-opening re-places the already-uploaded GPU image instantly.
  - Because Kitty mode stays in **Neovim Normal mode**, all `<leader>` shortcuts (e.g., `<leader>n`, `<leader>e`, `<leader>mk`) and split navigations work natively, and resizing/toggling splits automatically updates the preview geometry.
- **Auto-cleanup:** Exiting Neovim frees all Kitty GPU images (`d=I`) and closes active WebView/pre-warm jobs automatically.

### Preview Window Shortcuts

| Key | GTK Mode (`<leader>mw`) | Kitty Mode (`<leader>mk`) |
| :--- | :--- | :--- |
| `q` / `Esc` | Close window | Return to Neovim (saves scroll) |
| `i` | — | Return to Neovim to edit |
| `j` / `k` / `↑` / `↓` | Smooth scroll | GPU-cropped scroll |
| `d` / `u` / `Space` | Half-page scroll | Half-page scroll |
| `g` / `G` | Jump to top / bottom | Jump to top / bottom |
| Mouse wheel | Smooth scroll | GPU-cropped scroll |
| `r` | — | Force re-snapshot |
| `Ctrl` + `+` / `-` / `0` | Zoom in / out / reset | — |

## Offline Rendering Pipeline

1. **Markdown, Tables, Tasklists, Syntax Highlighting & Math:** Rendered locally via `pandoc -f gfm+tex_math_dollars -t html5 --math-method=mathml` (WebKit2 renders MathML natively with zero network requests). Falls back to `python-markdown` if `pandoc` is unavailable.
2. **GitHub Alerts:** Converts `> [!NOTE]`, `[!TIP]`, `[!IMPORTANT]`, `[!WARNING]`, and `[!CAUTION]` blockquotes into styled GitHub alert boxes.
3. **Mermaid Diagrams:** Loads local `mermaid.min.js` directly from disk (`~/.npm-global/lib/node_modules/@mermaid-js/mermaid-cli/node_modules/mermaid/dist/mermaid.min.js`, or override via `MD_WEBVIEW_MERMAID_JS`).
4. **Relative Images:** Resolved via the Markdown file's directory as `file://` base URI.

## System Dependencies

- `python3` with `PyGObject` (`gi`)
- `gtk3` + `webkit2gtk-4.1`
- `pandoc` (recommended for GFM, syntax highlighting, and MathML)
- Optional: local `mermaid.min.js` (e.g. from `@mermaid-js/mermaid-cli`) for offline Mermaid diagrams
