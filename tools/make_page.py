"""Build the side-by-side comparison page from baseline/ and antislop/ capture folders."""
import html
import json
import sys
from pathlib import Path

root = Path(sys.argv[1])          # folder holding baseline/, antislop/ and notes.json
notes = json.loads((root / "notes.json").read_text())
meta = notes["meta"]
sections = notes["sections"]

def figure(side, name, look):
    path = f"{side}/{name}-{look}.png"
    if not (root / path).exists():
        return f'<div class="missing">No {side} capture</div>'
    return f'<a href="{path}"><img src="{path}" alt="{html.escape(side)} {html.escape(name)} {look}" loading="lazy"></a>'

parts = []
toc = []
for section in sections:
    toc.append(f'<a href="#{section["id"]}">{html.escape(section["title"])}</a>')
    parts.append(f'<section id="{section["id"]}"><h2>{html.escape(section["title"])}</h2>')
    for item in section["items"]:
        verdict = item.get("verdict", "")
        parts.append(f'<article><h3>{html.escape(item["title"])}</h3>')
        for look in ("light", "dark"):
            parts.append(f'<div class="pair {look}"><figure><figcaption>Baseline, {look}</figcaption>'
                         f'{figure("baseline", item["name"], look)}</figure>'
                         f'<figure><figcaption>Antislop, {look}</figcaption>'
                         f'{figure("antislop", item["name"], look)}</figure></div>')
        parts.append(f'<p class="note"><span class="rule">{html.escape(item["rule"])}</span> '
                     f'{html.escape(item["note"])} <span class="verdict v-{verdict.split()[0].lower() if verdict else "none"}">'
                     f'{html.escape(verdict)}</span></p></article>')
    parts.append('</section>')

page = f"""<!doctype html>
<html lang="en"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>Antislop comparison</title>
<style>
:root {{ --bg:#f6f6f4; --fg:#1c1c1e; --muted:#5b5b60; --card:#ffffff; --line:#d9d9d6; --good:#1f6f3d; --bad:#9a2a1f; --mixed:#7a5300; }}
@media (prefers-color-scheme: dark) {{ :root:not([data-theme="light"]) {{ --bg:#161618; --fg:#ececee; --muted:#a3a3a8; --card:#202023; --line:#38383c; --good:#7fd49a; --bad:#ff9a8c; --mixed:#f2c46b; }} }}
:root[data-theme="dark"] {{ --bg:#161618; --fg:#ececee; --muted:#a3a3a8; --card:#202023; --line:#38383c; --good:#7fd49a; --bad:#ff9a8c; --mixed:#f2c46b; }}
body {{ margin:0; background:var(--bg); color:var(--fg); font:15px/1.5 -apple-system, system-ui, sans-serif; }}
header, main {{ max-width:1500px; margin:0 auto; padding:16px; }}
h1 {{ font-size:24px; margin:8px 0; }} h2 {{ font-size:19px; margin:32px 0 8px; border-bottom:1px solid var(--line); padding-bottom:4px; }}
h3 {{ font-size:15px; margin:16px 0 6px; }}
nav {{ display:flex; flex-wrap:wrap; gap:12px; font-size:14px; }} a {{ color:inherit; }}
.meta {{ color:var(--muted); font-size:14px; }}
.pair {{ display:grid; grid-template-columns:1fr 1fr; gap:12px; margin-bottom:10px; }}
figure {{ margin:0; background:var(--card); border:1px solid var(--line); border-radius:8px; padding:8px; min-width:0; }}
figcaption {{ font-size:12px; color:var(--muted); margin-bottom:6px; }}
img {{ max-width:100%; height:auto; display:block; margin:0 auto; }}
.missing {{ color:var(--muted); font-size:13px; padding:24px 0; text-align:center; }}
.note {{ background:var(--card); border:1px solid var(--line); border-radius:8px; padding:10px 12px; }}
.rule {{ font-weight:600; }} .verdict {{ font-weight:600; display:block; margin-top:4px; }}
.v-better {{ color:var(--good); }} .v-worse {{ color:var(--bad); }} .v-mixed, .v-neutral, .v-same {{ color:var(--mixed); }}
@media (max-width:700px) {{ .pair {{ grid-template-columns:1fr; }} }}
</style></head>
<body><header><h1>Pacemark: baseline vs antislop</h1>
<p class="meta">{html.escape(meta)}</p><nav>{''.join(toc)}</nav></header>
<main>{''.join(parts)}</main></body></html>
"""
(root / "index.html").write_text(page)
print(root / "index.html")
