#!/usr/bin/env python3
"""
100% Offline Standalone Markdown WebView Previewer (GTK3 + WebKit2 4.1)
- Renders GFM + LaTeX math (native MathML) + syntax highlighting via local `pandoc`
- Renders Mermaid diagrams offline via local `mermaid.min.js` (if present)
- GitHub-dark typography, tables, tasklists, callout alerts, and relative images
- Live-reloads on save while preserving scroll position
"""

import argparse
import base64
import fcntl
import hashlib
import html
import json
import os
import re
import select
import shutil
import signal
import struct
import subprocess
import sys
import termios
import tty
from pathlib import Path

ALERT_TITLES = {
    "NOTE": ("note", "Note"),
    "TIP": ("tip", "Tip"),
    "IMPORTANT": ("important", "Important"),
    "WARNING": ("warning", "Warning"),
    "CAUTION": ("caution", "Caution"),
}

MERMAID_CANDIDATES = [
    Path.home()
    / ".npm-global/lib/node_modules/@mermaid-js/mermaid-cli/node_modules/mermaid/dist/mermaid.min.js",
    Path("/usr/lib/node_modules/@mermaid-js/mermaid-cli/node_modules/mermaid/dist/mermaid.min.js"),
    Path("/usr/local/lib/node_modules/@mermaid-js/mermaid-cli/node_modules/mermaid/dist/mermaid.min.js"),
    Path("/usr/share/javascript/mermaid/mermaid.min.js"),
]


def find_mermaid_js() -> Path | None:
    env_path = os.environ.get("MD_WEBVIEW_MERMAID_JS")
    if env_path:
        p = Path(env_path).expanduser()
        if p.is_file():
            return p
    for candidate in MERMAID_CANDIDATES:
        if candidate.is_file():
            return candidate
    return None


def convert_github_alerts(body_html: str) -> str:
    pattern = re.compile(
        r"<blockquote>\s*<p>\[!(NOTE|TIP|IMPORTANT|WARNING|CAUTION)\](?:<br\s*/?>|\s*\n|\s*)(.*?)</p>(.*?)</blockquote>",
        re.DOTALL,
    )

    def repl(match: re.Match) -> str:
        kind_key = match.group(1)
        first_para = match.group(2).strip()
        rest = match.group(3).strip()
        css_cls, label = ALERT_TITLES[kind_key]
        parts = [f'<div class="markdown-alert markdown-alert-{css_cls}">']
        parts.append(f'<p class="markdown-alert-title">{label}</p>')
        if first_para:
            parts.append(f"<p>{first_para}</p>")
        if rest:
            parts.append(rest)
        parts.append("</div>")
        return "\n".join(parts)

    return pattern.sub(repl, body_html)


def convert_mermaid_blocks(body_html: str) -> str:
    # Pandoc with GFM emits either:
    #   <div class="sourceCode" ...><pre class="sourceCode mermaid"><code class="sourceCode mermaid">...</code></pre></div>
    # or:
    #   <pre class="mermaid"><code>...</code></pre>
    wrapped = re.compile(
        r'<div\s+class="sourceCode"[^>]*>\s*<pre\s+class="sourceCode mermaid"[^>]*>\s*<code[^>]*>(.*?)</code>\s*</pre>\s*</div>',
        re.DOTALL,
    )
    plain = re.compile(
        r'<pre\s+class="mermaid"[^>]*>\s*<code[^>]*>(.*?)</code>\s*</pre>',
        re.DOTALL,
    )

    def strip_tags_and_wrap(match: re.Match) -> str:
        raw = re.sub(r"<[^>]+>", "", match.group(1))
        unescaped = html.unescape(raw).strip()
        return f'<div class="mermaid">{html.escape(unescaped)}</div>'

    body_html = wrapped.sub(strip_tags_and_wrap, body_html)
    body_html = plain.sub(strip_tags_and_wrap, body_html)
    return body_html


def render_markdown_body(md_path: Path) -> str:
    try:
        md_text = md_path.read_text(encoding="utf-8", errors="replace")
    except OSError as exc:
        return f"<pre>Error reading {html.escape(str(md_path))}: {html.escape(str(exc))}</pre>"

    pandoc = shutil.which("pandoc")
    if pandoc:
        cmd = [
            pandoc,
            "-f",
            "gfm+tex_math_dollars",
            "-t",
            "html5",
            "--math-method=mathml",
        ]
        try:
            res = subprocess.run(
                cmd,
                input=md_text,
                text=True,
                capture_output=True,
                check=False,
            )
            if res.returncode == 0:
                body = convert_mermaid_blocks(res.stdout)
                body = convert_github_alerts(body)
                return body
        except OSError:
            pass

    # Fallback: python-markdown if pandoc is unavailable
    try:
        import markdown  # type: ignore

        body = markdown.markdown(
            md_text,
            extensions=["fenced_code", "tables", "toc", "sane_lists"],
        )
        return convert_github_alerts(body)
    except Exception:
        return f"<pre>{html.escape(md_text)}</pre>"


GITHUB_DARK_CSS = """
:root {
  color-scheme: dark;
  --bg: #0d1117;
  --bg-subtle: #161b22;
  --border: #30363d;
  --fg: #e6edf3;
  --fg-muted: #8b949e;
  --accent: #58a6ff;
  --code-bg: #161b22;
  --inline-code-bg: rgba(110, 118, 129, 0.35);
}
* { box-sizing: border-box; }
html {
  background: var(--bg);
  color: var(--fg);
  scroll-behavior: smooth;
}
body {
  margin: 0;
  padding: 32px 24px 72px;
  font-family: -apple-system, BlinkMacSystemFont, "Segoe UI", "Noto Sans", Helvetica, Arial, sans-serif;
  font-size: 16px;
  line-height: 1.65;
  background: var(--bg);
  color: var(--fg);
}
#content {
  max-width: 900px;
  margin: 0 auto;
  word-wrap: break-word;
}
h1, h2, h3, h4, h5, h6 {
  margin-top: 24px;
  margin-bottom: 16px;
  font-weight: 600;
  line-height: 1.25;
}
h1 { font-size: 2em; padding-bottom: 0.3em; border-bottom: 1px solid var(--border); }
h2 { font-size: 1.5em; padding-bottom: 0.3em; border-bottom: 1px solid var(--border); }
h3 { font-size: 1.25em; }
h4 { font-size: 1em; }
a { color: var(--accent); text-decoration: none; }
a:hover { text-decoration: underline; }
hr { height: 0.25em; padding: 0; margin: 24px 0; background-color: var(--border); border: 0; }
p, ul, ol, blockquote, table, pre, .mermaid, .markdown-alert { margin-top: 0; margin-bottom: 16px; }
ul, ol { padding-left: 2em; }
li + li { margin-top: 0.25em; }
input[type="checkbox"] {
  margin: 0 0.45em 0.2em -1.4em;
  vertical-align: middle;
  accent-color: var(--accent);
}
blockquote {
  margin-left: 0;
  padding: 0 1em;
  color: var(--fg-muted);
  border-left: 0.25em solid var(--border);
}
code {
  font-family: ui-monospace, SFMono-Regular, "JetBrains Mono", Menlo, Consolas, monospace;
  font-size: 85%;
  padding: 0.2em 0.4em;
  border-radius: 6px;
  background: var(--inline-code-bg);
}
pre {
  padding: 16px;
  overflow: auto;
  font-size: 87%;
  line-height: 1.45;
  background: var(--code-bg);
  border: 1px solid var(--border);
  border-radius: 8px;
}
pre code {
  padding: 0;
  font-size: 100%;
  background: transparent;
  border-radius: 0;
}
div.sourceCode { overflow: auto; margin-bottom: 16px; }
div.sourceCode pre { margin-bottom: 0; }
/* Pandoc Skylighting syntax tokens (GitHub Dark palette) */
code span.kw { color: #ff7b72; font-weight: 600; }
code span.dt { color: #ffa657; }
code span.dv, code span.bn, code span.fl { color: #79c0ff; }
code span.ch, code span.st, code span.vs { color: #a5d6ff; }
code span.co, code span.do, code span.an { color: #8b949e; font-style: italic; }
code span.fu { color: #d2a8ff; }
code span.op { color: #ff7b72; }
code span.cf { color: #ff7b72; font-weight: 600; }
code span.bu { color: #79c0ff; }
code span.va { color: #e6edf3; }
code span.pp { color: #ff7b72; }
code span.at { color: #79c0ff; }
code span.er { color: #f85149; text-decoration: underline; }
table {
  border-spacing: 0;
  border-collapse: collapse;
  display: block;
  width: max-content;
  max-width: 100%;
  overflow: auto;
}
table th, table td {
  padding: 6px 13px;
  border: 1px solid var(--border);
}
table th {
  font-weight: 600;
  background: var(--bg-subtle);
}
table tr:nth-child(2n) { background: rgba(22, 27, 34, 0.55); }
img {
  max-width: 100%;
  height: auto;
  border-radius: 6px;
}
math {
  font-size: 1.08em;
}
math[display="block"] {
  display: block;
  margin: 16px auto;
  text-align: center;
  overflow-x: auto;
}
.mermaid {
  display: flex;
  justify-content: center;
  padding: 16px;
  background: var(--bg-subtle);
  border: 1px solid var(--border);
  border-radius: 8px;
  overflow-x: auto;
}
.mermaid svg { max-width: 100%; height: auto; }
.markdown-alert {
  padding: 12px 16px;
  border-left: 4px solid var(--border);
  border-radius: 0 6px 6px 0;
  background: var(--bg-subtle);
}
.markdown-alert > :last-child { margin-bottom: 0; }
.markdown-alert-title {
  font-weight: 600;
  margin-bottom: 6px;
}
.markdown-alert-note { border-left-color: #1f6feb; }
.markdown-alert-note .markdown-alert-title { color: #58a6ff; }
.markdown-alert-tip { border-left-color: #238636; }
.markdown-alert-tip .markdown-alert-title { color: #3fb950; }
.markdown-alert-important { border-left-color: #8957e5; }
.markdown-alert-important .markdown-alert-title { color: #a371f7; }
.markdown-alert-warning { border-left-color: #9e6a03; }
.markdown-alert-warning .markdown-alert-title { color: #d29922; }
.markdown-alert-caution { border-left-color: #da3633; }
.markdown-alert-caution .markdown-alert-title { color: #f85149; }
"""


TRANSPARENT_KITTY_CSS = """
html, body {
  background: transparent !important;
}
pre, .mermaid, .markdown-alert {
  background: rgba(22, 27, 34, 0.78) !important;
}
table th {
  background: rgba(22, 27, 34, 0.82) !important;
}
table tr:nth-child(2n) {
  background: rgba(22, 27, 34, 0.48) !important;
}
code {
  background: rgba(110, 118, 129, 0.42) !important;
}
pre code {
  background: transparent !important;
}
"""


def build_document_html(
    title: str,
    body_html: str,
    mermaid_js: Path | None,
    transparent: bool = False,
) -> str:
    mermaid_tag = ""
    if mermaid_js:
        mermaid_uri = mermaid_js.resolve().as_uri()
        mermaid_tag = f'<script src="{html.escape(mermaid_uri)}"></script>'
    extra_css = TRANSPARENT_KITTY_CSS if transparent else ""

    return f"""<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>{html.escape(title)}</title>
<style>{GITHUB_DARK_CSS}{extra_css}</style>
{mermaid_tag}
</head>
<body>
<article id="content">{body_html}</article>
<script>
function renderMermaid() {{
  if (typeof mermaid === "undefined") return;
  try {{
    mermaid.initialize({{
      startOnLoad: false,
      theme: "dark",
      securityLevel: "loose",
    }});
    mermaid.run({{ querySelector: "#content .mermaid" }});
  }} catch (e) {{
    console.error("Mermaid render error:", e);
  }}
}}

window.__updateMarkdown = function(b64Html) {{
  const scrollY = window.scrollY;
  const bin = atob(b64Html);
  const bytes = new Uint8Array(bin.length);
  for (let i = 0; i < bin.length; i++) bytes[i] = bin.charCodeAt(i);
  const decoded = new TextDecoder("utf-8").decode(bytes);
  document.getElementById("content").innerHTML = decoded;
  renderMermaid();
  window.scrollTo({{ top: scrollY, behavior: "instant" }});
}};

document.addEventListener("DOMContentLoaded", renderMermaid);
</script>
</body>
</html>
"""


def run_gui(md_path: Path) -> int:
    import gi  # type: ignore

    gi.require_version("Gdk", "3.0")
    gi.require_version("Gtk", "3.0")
    gi.require_version("WebKit2", "4.1")
    from gi.repository import Gdk, GLib, Gtk, WebKit2  # type: ignore

    mermaid_js = find_mermaid_js()
    base_uri = md_path.parent.resolve().as_uri() + "/"

    win = Gtk.Window(title=f"Markdown Preview — {md_path.name}")
    win.set_default_size(980, 780)
    win.connect("destroy", Gtk.main_quit)

    webview = WebKit2.WebView()
    settings = webview.get_settings()
    settings.set_enable_javascript(True)
    settings.set_allow_file_access_from_file_urls(True)
    settings.set_allow_universal_access_from_file_urls(True)
    settings.set_enable_smooth_scrolling(True)

    # Dark background before first paint
    rgba = Gdk.RGBA()
    rgba.parse("#0d1117")
    webview.set_background_color(rgba)

    def on_decide_policy(_view, decision, decision_type):
        if decision_type == WebKit2.PolicyDecisionType.NAVIGATION_ACTION:
            nav = decision.get_navigation_action()
            uri = nav.get_request().get_uri() or ""
            if uri.startswith(("http://", "https://")):
                decision.ignore()
                try:
                    Gtk.show_uri_on_window(win, uri, Gdk.CURRENT_TIME)
                except Exception:
                    subprocess.Popen(["xdg-open", uri])
                return True
        return False

    webview.connect("decide-policy", on_decide_policy)

    def on_key_press(_widget, event):
        keyval = event.keyval
        state = event.state
        ctrl = bool(state & Gdk.ModifierType.CONTROL_MASK)
        if keyval in (Gdk.KEY_q, Gdk.KEY_Escape):
            Gtk.main_quit()
            return True
        if not ctrl and keyval == Gdk.KEY_j:
            webview.run_javascript("window.scrollBy({top: 80, behavior: 'smooth'});", None, None)
            return True
        if not ctrl and keyval == Gdk.KEY_k:
            webview.run_javascript("window.scrollBy({top: -80, behavior: 'smooth'});", None, None)
            return True
        if not ctrl and keyval == Gdk.KEY_d:
            webview.run_javascript("window.scrollBy({top: window.innerHeight * 0.5, behavior: 'smooth'});", None, None)
            return True
        if not ctrl and keyval == Gdk.KEY_u:
            webview.run_javascript("window.scrollBy({top: -window.innerHeight * 0.5, behavior: 'smooth'});", None, None)
            return True
        if not ctrl and keyval == Gdk.KEY_g:
            webview.run_javascript("window.scrollTo({top: 0, behavior: 'smooth'});", None, None)
            return True
        if not ctrl and keyval == Gdk.KEY_G:
            webview.run_javascript("window.scrollTo({top: document.body.scrollHeight, behavior: 'smooth'});", None, None)
            return True
        if ctrl and keyval in (Gdk.KEY_plus, Gdk.KEY_equal):
            webview.set_zoom_level(min(3.0, webview.get_zoom_level() + 0.1))
            return True
        if ctrl and keyval == Gdk.KEY_minus:
            webview.set_zoom_level(max(0.5, webview.get_zoom_level() - 0.1))
            return True
        if ctrl and keyval == Gdk.KEY_0:
            webview.set_zoom_level(1.0)
            return True
        return False

    win.connect("key-press-event", on_key_press)

    initial_body = render_markdown_body(md_path)
    initial_doc = build_document_html(md_path.name, initial_body, mermaid_js)
    webview.load_html(initial_doc, base_uri)

    last_sig = None

    def file_sig():
        try:
            st = md_path.stat()
            return (st.st_mtime_ns, st.st_size)
        except OSError:
            return None

    last_sig = file_sig()

    def poll_file():
        nonlocal last_sig
        sig = file_sig()
        if sig is not None and sig != last_sig:
            last_sig = sig
            new_body = render_markdown_body(md_path)
            b64 = base64.b64encode(new_body.encode("utf-8")).decode("ascii")
            webview.run_javascript(f"window.__updateMarkdown({json.dumps(b64)});", None, None)
        return True

    GLib.timeout_add(250, poll_file)

    win.add(webview)
    win.show_all()

    signal.signal(signal.SIGINT, lambda *_: Gtk.main_quit())
    signal.signal(signal.SIGTERM, lambda *_: Gtk.main_quit())

    Gtk.main()
    return 0


def get_cache_dir() -> Path:
    shm = Path("/dev/shm")
    base = shm if shm.is_dir() and os.access(shm, os.W_OK) else Path("/tmp")
    cache_dir = base / f"md_webview_cache_{os.getuid()}"
    cache_dir.mkdir(parents=True, exist_ok=True)
    return cache_dir


def file_hash(md_path: Path) -> str:
    return hashlib.sha256(str(md_path).encode("utf-8")).hexdigest()[:16]


def cache_png_path(md_path: Path, width_px: int) -> Path:
    st = md_path.stat()
    key_raw = f"v2_alpha|{md_path}|{st.st_mtime_ns}|{st.st_size}|{width_px}"
    key = hashlib.sha256(key_raw.encode("utf-8")).hexdigest()[:20]
    return get_cache_dir() / f"{file_hash(md_path)}_{key}.png"


def scroll_state_path(md_path: Path) -> Path:
    return get_cache_dir() / f"{file_hash(md_path)}.scroll"


def last_width_path() -> Path:
    return get_cache_dir() / "last_width"


def load_last_width(default: int = 1200) -> int:
    try:
        val = int(last_width_path().read_text(encoding="utf-8").strip())
        return max(320, val)
    except Exception:
        return default


def save_last_width(width_px: int) -> None:
    try:
        last_width_path().write_text(str(max(320, int(width_px))), encoding="utf-8")
    except OSError:
        pass


def read_png_dimensions(png_path: Path) -> tuple[int, int]:
    with png_path.open("rb") as f:
        header = f.read(24)
    if len(header) < 24 or header[:8] != b"\x89PNG\r\n\x1a\n":
        raise ValueError(f"Invalid PNG file: {png_path}")
    w, h = struct.unpack(">II", header[16:24])
    return w, h


def render_snapshot_png(md_path: Path, width_px: int, force: bool = False) -> Path:
    target_png = cache_png_path(md_path, width_px)
    if not force and target_png.is_file() and target_png.stat().st_size > 0:
        return target_png

    # Gtk.OffscreenWindow has no OpenGL context; disable WebKit2 GL compositing for offscreen snapshots
    os.environ.setdefault("WEBKIT_DISABLE_COMPOSITING_MODE", "1")
    os.environ.setdefault("WEBKIT_DISABLE_DMABUF_RENDERER", "1")

    import warnings
    warnings.filterwarnings("ignore", category=DeprecationWarning)
    import gi  # type: ignore

    gi.require_version("Gdk", "3.0")
    gi.require_version("Gtk", "3.0")
    gi.require_version("WebKit2", "4.1")
    from gi.repository import Gdk, GLib, Gtk, WebKit2  # type: ignore

    mermaid_js = find_mermaid_js()
    base_uri = md_path.parent.resolve().as_uri() + "/"
    body_html = render_markdown_body(md_path)
    doc_html = build_document_html(md_path.name, body_html, mermaid_js, transparent=True)

    offscreen = Gtk.OffscreenWindow()
    screen = offscreen.get_screen()
    if screen is not None:
        visual = screen.get_rgba_visual()
        if visual is not None:
            offscreen.set_visual(visual)
    offscreen.set_app_paintable(True)
    offscreen.set_default_size(width_px, 800)

    webview = WebKit2.WebView()
    webview.set_size_request(width_px, 800)
    settings = webview.get_settings()
    settings.set_enable_javascript(True)
    settings.set_allow_file_access_from_file_urls(True)
    settings.set_allow_universal_access_from_file_urls(True)
    if hasattr(WebKit2, "HardwareAccelerationPolicy"):
        settings.set_hardware_acceleration_policy(WebKit2.HardwareAccelerationPolicy.NEVER)

    rgba = Gdk.RGBA(0.0, 0.0, 0.0, 0.0)
    webview.set_background_color(rgba)

    offscreen.add(webview)
    offscreen.show_all()

    result: dict[str, object] = {"error": None}
    tmp_png = target_png.with_suffix(".tmp.png")
    snapshot_started = False

    def on_snapshot_ready(view, async_res):
        try:
            surface = view.get_snapshot_finish(async_res)
            surface.write_to_png(str(tmp_png))
            os.replace(tmp_png, target_png)
            # Prune older cached snapshots for this same file
            prefix = f"{file_hash(md_path)}_"
            for old in get_cache_dir().glob(f"{prefix}*.png"):
                if old != target_png:
                    try:
                        old.unlink()
                    except OSError:
                        pass
        except Exception as exc:
            result["error"] = exc
        finally:
            Gtk.main_quit()

    def trigger_snapshot():
        webview.get_snapshot(
            WebKit2.SnapshotRegion.FULL_DOCUMENT,
            WebKit2.SnapshotOptions.NONE,
            None,
            on_snapshot_ready,
        )
        return False

    def on_height_ready(view, async_res):
        try:
            js_res = view.run_javascript_finish(async_res)
            val = js_res.get_js_value()
            doc_h = int(val.to_double()) if val else 800
            doc_h = max(800, min(doc_h + 48, 32000))
            webview.set_size_request(width_px, doc_h)
            offscreen.resize(width_px, doc_h)
        except Exception:
            pass
        GLib.timeout_add(120, trigger_snapshot)

    def after_mermaid_delay():
        webview.run_javascript(
            "Math.max(document.body.scrollHeight, document.documentElement.scrollHeight)",
            None,
            on_height_ready,
        )
        return False

    def on_load_changed(_view, load_event):
        nonlocal snapshot_started
        if load_event == WebKit2.LoadEvent.FINISHED and not snapshot_started:
            snapshot_started = True
            # Give Mermaid JS a moment to render SVGs if present
            delay = 260 if 'class="mermaid"' in body_html else 80
            GLib.timeout_add(delay, after_mermaid_delay)

    webview.connect("load-changed", on_load_changed)
    webview.load_html(doc_html, base_uri)

    # Safety timeout so offscreen render can never hang forever
    def on_timeout():
        result["error"] = TimeoutError("Timed out rendering offscreen WebKit2 snapshot")
        Gtk.main_quit()
        return False

    GLib.timeout_add_seconds(15, on_timeout)
    Gtk.main()
    offscreen.destroy()

    if result["error"] is not None:
        raise result["error"]  # type: ignore[misc]
    return target_png


def get_term_size(tty_fd: int) -> tuple[int, int, int, int]:
    buf = fcntl.ioctl(tty_fd, termios.TIOCGWINSZ, b"\x00" * 8)
    rows, cols, xpixel, ypixel = struct.unpack("HHHH", buf)
    rows = max(rows, 5)
    cols = max(cols, 20)
    if xpixel == 0 or ypixel == 0:
        xpixel = cols * 10
        ypixel = rows * 20
    return rows, cols, xpixel, ypixel


def kitty_write(tty_fd: int, cmd: str) -> None:
    data = cmd.encode("utf-8")
    view = memoryview(data)
    written = 0
    while written < len(data):
        written += os.write(tty_fd, view[written:])


def kitty_transmit_file(tty_fd: int, png_path: Path, img_id: int = 1) -> None:
    payload = base64.b64encode(str(png_path).encode("utf-8")).decode("ascii")
    kitty_write(tty_fd, f"\x1b_Ga=t,f=100,t=f,i={img_id},q=2;{payload}\x1b\\")


def kitty_place_slice(
    tty_fd: int,
    img_id: int,
    scroll_y: int,
    view_w: int,
    view_h: int,
    cols: int,
    view_rows: int,
    win_row: int = 1,
    win_col: int = 1,
) -> None:
    # Save cursor, jump to exact Neovim window top-left, place cropped image, restore cursor
    kitty_write(
        tty_fd,
        f"\x1b7\x1b[{win_row};{win_col}H"
        f"\x1b_Ga=p,i={img_id},p=1,x=0,y={scroll_y},w={view_w},h={view_h},c={cols},r={view_rows},C=1,q=2\x1b\\"
        f"\x1b8",
    )


def kitty_delete_placement(tty_fd: int, img_id: int = 1) -> None:
    # Lowercase d=i deletes only the placement (p=1), keeping the decoded image in Kitty's GPU memory
    kitty_write(tty_fd, f"\x1b_Ga=d,d=i,i={img_id},p=1,q=2\x1b\\")


def kitty_delete_image(tty_fd: int, img_id: int = 1) -> None:
    # Uppercase d=I deletes placements AND frees the stored image data from Kitty's GPU memory
    kitty_write(tty_fd, f"\x1b_Ga=d,d=I,i={img_id},q=2\x1b\\")


def load_saved_scroll(md_path: Path) -> int:
    p = scroll_state_path(md_path)
    try:
        return max(0, int(p.read_text(encoding="utf-8").strip()))
    except Exception:
        return 0


def save_scroll(md_path: Path, scroll_y: int) -> None:
    try:
        scroll_state_path(md_path).write_text(str(max(0, int(scroll_y))), encoding="utf-8")
    except OSError:
        pass


def open_host_kitty_tty():
    """Open the real host Kitty TTY (bypassing Neovim's libvterm PTY if running inside termopen)."""
    nvim_pid = os.environ.get("NVIM_PID")
    if nvim_pid:
        for fd_num in (1, 0, 2):
            try:
                tty_path = os.readlink(f"/proc/{nvim_pid}/fd/{fd_num}")
                if tty_path.startswith("/dev/pts/") or tty_path.startswith("/dev/tty"):
                    return open(tty_path, "wb", buffering=0)
            except OSError:
                continue
    try:
        return open("/dev/tty", "wb", buffering=0)
    except OSError:
        return None


def run_kitty(md_path: Path) -> int:
    if not sys.stdin.isatty():
        print("Error: --mode kitty requires an interactive TTY.", file=sys.stderr)
        return 1

    host_tty = open_host_kitty_tty()
    if host_tty is None:
        print("Error: could not open host Kitty TTY.", file=sys.stderr)
        return 1

    in_fd = sys.stdin.fileno()
    out_fd = sys.stdout.fileno()
    gfx_fd = host_tty.fileno()

    embedded = bool(os.environ.get("NVIM_PID"))
    pos_file_env = os.environ.get("NVIM_WIN_POS_FILE")
    pos_file = Path(pos_file_env) if pos_file_env else None
    last_pos_mtime = None

    def read_nvim_bounds() -> tuple[int, int, int, int] | None:
        nonlocal last_pos_mtime
        if pos_file and pos_file.is_file():
            try:
                st = pos_file.stat()
                last_pos_mtime = st.st_mtime_ns
                parts = pos_file.read_text(encoding="utf-8").strip().split(",")
                if len(parts) == 4:
                    c, r, w, h = (int(x) for x in parts)
                    return c, r, max(10, w), max(3, h)
            except Exception:
                pass
        if embedded:
            try:
                c = int(os.environ.get("NVIM_WIN_COL", "1"))
                r = int(os.environ.get("NVIM_WIN_ROW", "1"))
                w = int(os.environ.get("NVIM_WIN_WIDTH", "0"))
                h = int(os.environ.get("NVIM_WIN_HEIGHT", "0"))
                if w > 0 and h > 0:
                    return c, r, max(10, w), max(3, h)
            except ValueError:
                pass
        return None

    def compute_geometry():
        t_rows, t_cols, t_xpx, t_ypx = get_term_size(gfx_fd)
        cell_w = max(1, t_xpx // t_cols)
        cell_h = max(1, t_ypx // t_rows)
        if embedded:
            bounds = read_nvim_bounds()
            if bounds:
                win_col, win_row, w_cols, w_rows = bounds
            else:
                win_row = int(os.environ.get("NVIM_WIN_ROW", "1"))
                win_col = int(os.environ.get("NVIM_WIN_COL", "1"))
                w_rows, w_cols, _, _ = get_term_size(out_fd)
            view_cols = max(10, w_cols)
            view_rows = max(2, w_rows - 1)
        else:
            win_row, win_col = 1, 1
            view_cols = t_cols
            view_rows = max(2, t_rows - 1)
        view_w = view_cols * cell_w
        view_h = view_rows * cell_h
        return win_row, win_col, view_cols, view_rows, view_w, view_h, cell_h

    img_id = (os.getpid() % 60000) + 100
    win_row, win_col, view_cols, view_rows, view_w, view_h, cell_h = compute_geometry()
    save_last_width(view_w)

    def current_file_sig():
        try:
            st = md_path.stat()
            return (st.st_mtime_ns, st.st_size)
        except OSError:
            return None

    png_path = render_snapshot_png(md_path, view_w)
    img_w, img_h = read_png_dimensions(png_path)
    loaded_sig = (current_file_sig(), view_w)
    scroll_y = load_saved_scroll(md_path)
    visible = True
    resized = False

    def handle_winch(_signum, _frame):
        nonlocal resized
        resized = True

    signal.signal(signal.SIGWINCH, handle_winch)

    old_termios = termios.tcgetattr(in_fd)

    def draw_frame():
        nonlocal scroll_y
        if not visible:
            return
        crop_w = min(view_w, img_w)
        crop_h = min(view_h, img_h)
        max_scroll = max(0, img_h - crop_h)
        scroll_y = max(0, min(scroll_y, max_scroll))
        kitty_place_slice(gfx_fd, img_id, scroll_y, crop_w, crop_h, view_cols, view_rows, win_row, win_col)
        pct = 100 if max_scroll == 0 else int((scroll_y / max_scroll) * 100)
        bar = f" {md_path.name}  [{pct:3d}%]  j/k/d/u/g/G: scroll  r: refresh  i/q/Esc: edit "
        bar = bar[:view_cols].ljust(view_cols)
        bar_row = view_rows + 1
        kitty_write(out_fd, f"\x1b[{bar_row};1H\x1b[48;2;22;27;34m\x1b[38;2;230;237;243m{bar}\x1b[0m")

    def pos_file_changed() -> bool:
        if not pos_file or not pos_file.is_file():
            return False
        try:
            return pos_file.stat().st_mtime_ns != last_pos_mtime
        except OSError:
            return False

    try:
        tty.setraw(in_fd)
        if embedded:
            kitty_write(out_fd, "\x1b[?25l\x1b[2J\x1b[H")
        else:
            kitty_write(out_fd, "\x1b[?1049h\x1b[?25l\x1b[?1000h\x1b[?1006h\x1b[2J\x1b[H")
        kitty_transmit_file(gfx_fd, png_path, img_id=img_id)
        draw_frame()

        while True:
            if visible and (resized or pos_file_changed()):
                resized = False
                old_view_w = view_w
                win_row, win_col, view_cols, view_rows, view_w, view_h, cell_h = compute_geometry()
                kitty_write(out_fd, "\x1b[2J\x1b[H")
                if view_w != old_view_w:
                    save_last_width(view_w)
                    png_path = render_snapshot_png(md_path, view_w)
                    img_w, img_h = read_png_dimensions(png_path)
                    loaded_sig = (current_file_sig(), view_w)
                    kitty_delete_image(gfx_fd, img_id)
                    kitty_transmit_file(gfx_fd, png_path, img_id=img_id)
                draw_frame()

            ready, _, _ = select.select([in_fd], [], [], 0.1)
            if not ready:
                continue

            ch = os.read(in_fd, 64)
            if not ch:
                break

            # Persistent hide/show/quit protocol for embedded Neovim zero-delay toggling
            if embedded and ch == b"Q":
                break
            elif embedded and ch == b"H":
                visible = False
                save_scroll(md_path, scroll_y)
                kitty_delete_placement(gfx_fd, img_id)
                continue
            elif embedded and ch == b"S":
                visible = True
                resized = False
                win_row, win_col, view_cols, view_rows, view_w, view_h, cell_h = compute_geometry()
                sig = (current_file_sig(), view_w)
                kitty_write(out_fd, "\x1b[2J\x1b[H")
                if sig != loaded_sig:
                    save_last_width(view_w)
                    png_path = render_snapshot_png(md_path, view_w)
                    img_w, img_h = read_png_dimensions(png_path)
                    loaded_sig = sig
                    kitty_delete_image(gfx_fd, img_id)
                    kitty_transmit_file(gfx_fd, png_path, img_id=img_id)
                draw_frame()
                continue

            if not visible:
                continue

            if ch in (b"q", b"i", b"\x03", b"\x1b"):
                if not embedded:
                    break
                continue
            elif ch in (b"j", b"\x1b[B"):
                scroll_y += max(40, cell_h * 3)
                draw_frame()
            elif ch in (b"k", b"\x1b[A"):
                scroll_y -= max(40, cell_h * 3)
                draw_frame()
            elif ch in (b"d", b" ", b"\x1b[6~"):
                scroll_y += max(80, view_h // 2)
                draw_frame()
            elif ch in (b"u", b"\x1b[5~"):
                scroll_y -= max(80, view_h // 2)
                draw_frame()
            elif ch in (b"g", b"\x1b[H"):
                scroll_y = 0
                draw_frame()
            elif ch in (b"G", b"\x1b[F"):
                scroll_y = img_h
                draw_frame()
            elif ch == b"r":
                png_path = render_snapshot_png(md_path, view_w, force=True)
                img_w, img_h = read_png_dimensions(png_path)
                loaded_sig = (current_file_sig(), view_w)
                kitty_delete_image(gfx_fd, img_id)
                kitty_transmit_file(gfx_fd, png_path, img_id=img_id)
                draw_frame()
            elif ch.startswith(b"\x1b[<"):
                # SGR mouse wheel: 64 = wheel up, 65 = wheel down
                m = re.match(rb"\x1b\[<(\d+);", ch)
                if m:
                    btn = int(m.group(1))
                    if btn == 64:
                        scroll_y -= max(48, cell_h * 4)
                        draw_frame()
                    elif btn == 65:
                        scroll_y += max(48, cell_h * 4)
                        draw_frame()
    finally:
        save_scroll(md_path, scroll_y)
        kitty_delete_image(gfx_fd, img_id)
        if embedded:
            kitty_write(out_fd, "\x1b[?25h")
        else:
            kitty_write(out_fd, "\x1b[?1006l\x1b[?1000l\x1b[?25h\x1b[?1049l")
        termios.tcsetattr(in_fd, termios.TCSADRAIN, old_termios)
        host_tty.close()

    return 0


def main() -> int:
    parser = argparse.ArgumentParser(description="Offline GTK3/WebKit2 & Kitty Markdown Previewer")
    parser.add_argument("file", help="Path to Markdown file")
    parser.add_argument(
        "--mode",
        choices=["gtk", "kitty"],
        default="gtk",
        help="Preview mode: 'gtk' standalone window or 'kitty' cached PNG graphics view",
    )
    parser.add_argument(
        "--render-only",
        action="store_true",
        help="Print rendered HTML to stdout and exit (for testing)",
    )
    parser.add_argument(
        "--snapshot-only",
        action="store_true",
        help="Render and cache offscreen PNG to /dev/shm, print path, and exit",
    )
    parser.add_argument(
        "--width",
        type=int,
        default=0,
        help="Viewport pixel width for --snapshot-only (default: last Kitty width or 1200)",
    )
    args = parser.parse_args()

    md_path = Path(args.file).expanduser().resolve()
    if not md_path.is_file():
        print(f"Error: file not found: {md_path}", file=sys.stderr)
        return 1

    if args.render_only:
        body = render_markdown_body(md_path)
        print(build_document_html(md_path.name, body, find_mermaid_js()))
        return 0

    if args.snapshot_only:
        width = args.width if args.width > 0 else load_last_width(1200)
        png = render_snapshot_png(md_path, max(320, width))
        print(str(png))
        return 0

    if args.mode == "kitty":
        return run_kitty(md_path)

    return run_gui(md_path)


if __name__ == "__main__":
    raise SystemExit(main())
