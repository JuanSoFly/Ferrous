#!/usr/bin/env python3
"""
Ferrous Reader — Release Downloads Chart Generator
Fetches GitHub release download counts and writes a clean Kindle-inspired SVG
chart to assets/downloads-graph.svg.
"""

from collections import defaultdict
import gzip
from html import escape
import json
import math
import os
from pathlib import Path
import re
import ssl
import sys
import urllib.error
import urllib.request

REPO = os.environ.get("GITHUB_REPOSITORY", "JuanSoFly/Ferrous")
API_URL = f"https://api.github.com/repos/{REPO}/releases"
MAX_SERIES = 7
SEMVER_MINOR_RE = re.compile(r"^v?(\d+)\.(\d+)")


def fetch_releases():
    token = os.environ.get("GITHUB_TOKEN")
    headers = {
        "User-Agent": "Ferrous-Downloads-Updater",
        "Accept": "application/vnd.github+json",
        "Accept-Encoding": "gzip",
    }
    if token:
        headers["Authorization"] = f"Bearer {token}"

    try:
        ctx = ssl.create_default_context()
    except Exception:
        ctx = ssl._create_unverified_context()

    all_releases = []
    page = 1
    per_page = 100

    while True:
        url = f"{API_URL}?per_page={per_page}&page={page}"
        req = urllib.request.Request(url, headers=headers)

        try:
            try:
                resp = urllib.request.urlopen(req, context=ctx, timeout=20)
            except (ssl.SSLError, urllib.error.URLError):
                ctx = ssl._create_unverified_context()
                resp = urllib.request.urlopen(req, context=ctx, timeout=20)

            with resp:
                raw = resp.read()
                if resp.info().get("Content-Encoding") == "gzip":
                    raw = gzip.decompress(raw)
                data = json.loads(raw.decode("utf-8"))
        except Exception as e:
            print(f"Error fetching releases page {page}: {e}", file=sys.stderr)
            raise

        if not isinstance(data, list) or not data:
            break

        all_releases.extend(data)
        if len(data) < per_page:
            break
        page += 1

    return all_releases


def compute_milestones(releases):
    def get_dl(release):
        return sum(a.get("download_count", 0) for a in release.get("assets", []))

    # Identify the latest published stable release (non-prerelease, non-draft)
    latest_stable_tag = None
    for release in releases:
        if not release.get("prerelease") and not release.get("draft"):
            latest_stable_tag = release.get("tag_name")
            break

    if not latest_stable_tag:
        latest_stable_tag = (
            releases[0].get("tag_name", "v1.0.0").split("-")[0]
            if releases
            else "v1.0.0"
        )

    # Dynamically group downloads by (major, minor) series
    series_totals = defaultdict(int)
    for release in releases:
        tag = release.get("tag_name", "")
        dl = get_dl(release)
        match = SEMVER_MINOR_RE.match(tag)
        if match:
            key = (int(match.group(1)), int(match.group(2)))
        else:
            key = (0, 0)
        series_totals[key] += dl

    sorted_keys = sorted(series_totals.keys())
    if not sorted_keys:
        return {
            "total": 0,
            "latest_tag": latest_stable_tag,
            "points": [
                {
                    "label": latest_stable_tag,
                    "delta": 0,
                    "prior": 0,
                    "cumulative": 0,
                    "is_latest": True,
                }
            ],
        }

    # Keep the most recent MAX_SERIES minor versions; roll older ones into prior base
    prior_overflow = 0
    if len(sorted_keys) > MAX_SERIES:
        for old_key in sorted_keys[:-MAX_SERIES]:
            prior_overflow += series_totals[old_key]
        sorted_keys = sorted_keys[-MAX_SERIES:]

    points = []
    running = prior_overflow
    for idx, (major, minor) in enumerate(sorted_keys):
        is_latest = idx == len(sorted_keys) - 1
        delta = series_totals[(major, minor)]
        prior = running
        running += delta
        label = latest_stable_tag if is_latest else f"v{major}.{minor}"
        points.append(
            {
                "label": label,
                "delta": delta,
                "prior": prior,
                "cumulative": running,
                "is_latest": is_latest,
            }
        )

    return {
        "total": running,
        "latest_tag": latest_stable_tag,
        "points": points,
    }


def nice_axis_max(total, intervals=4):
    """Return a clean human-readable Y-axis upper bound with headroom."""
    target = max(total * 1.14, 40)
    raw_step = target / intervals
    magnitude = 10 ** math.floor(math.log10(raw_step))
    normalized = raw_step / magnitude

    for mult in (1, 1.5, 2, 2.5, 3, 4, 5, 7.5, 10):
        if normalized <= mult:
            step = mult * magnitude
            break
    else:
        step = 10 * magnitude

    step_int = max(1, int(round(step)))
    return step_int * intervals, step_int


def build_rounded_top_bar_path(x, y, w, h, r=6):
    """SVG path for a rectangle with rounded top corners and a crisp flat base."""
    if h <= 0:
        return ""
    r = min(r, w / 2, h)
    bottom = y + h
    return (
        f"M {x:.1f} {bottom:.1f} "
        f"L {x:.1f} {y + r:.1f} "
        f"Q {x:.1f} {y:.1f} {x + r:.1f} {y:.1f} "
        f"L {x + w - r:.1f} {y:.1f} "
        f"Q {x + w:.1f} {y:.1f} {x + w:.1f} {y + r:.1f} "
        f"L {x + w:.1f} {bottom:.1f} Z"
    )


def generate_svg(data):
    total = data["total"]
    latest_tag = data["latest_tag"]
    points = data["points"]
    count = len(points)

    # Layout metrics (800 x 340 card)
    width = 800
    height = 340
    plot_left = 74.0
    plot_right = 764.0
    plot_top = 108.0
    plot_bottom = 268.0
    plot_height = plot_bottom - plot_top

    intervals = 4
    max_scale, step = nice_axis_max(total, intervals=intervals)

    def to_y(val):
        return round(plot_bottom - (val / float(max_scale)) * plot_height, 1)

    # Column geometry
    slot = (plot_right - plot_left) / max(count, 1)
    bar_w = round(min(54.0, slot * 0.42), 1)
    coords = []
    for i, pt in enumerate(points):
        cx = round(plot_left + slot * (i + 0.5), 1)
        cy = to_y(pt["cumulative"])
        prior_y = to_y(pt["prior"])
        coords.append(
            {
                **pt,
                "cx": cx,
                "cy": cy,
                "prior_y": prior_y,
                "bar_x": round(cx - bar_w / 2, 1),
            }
        )

    # Smooth horizontal-tangent cubic Bezier curve
    curve_parts = [f"M {coords[0]['cx']:.1f} {coords[0]['cy']:.1f}"]
    for prev, curr in zip(coords, coords[1:]):
        mid_x = round((prev["cx"] + curr["cx"]) / 2, 1)
        curve_parts.append(
            f"C {mid_x:.1f} {prev['cy']:.1f}, {mid_x:.1f} {curr['cy']:.1f}, "
            f"{curr['cx']:.1f} {curr['cy']:.1f}"
        )
    curve_d = " ".join(curve_parts)
    area_d = (
        f"M {coords[0]['cx']:.1f} {plot_bottom:.1f} "
        f"L {coords[0]['cx']:.1f} {coords[0]['cy']:.1f} "
        + " ".join(curve_parts[1:])
        + f" L {coords[-1]['cx']:.1f} {plot_bottom:.1f} Z"
    )

    # Gridlines & Y-axis labels
    grid_lines = []
    for i in range(1, intervals + 1):
        val = step * i
        gy = to_y(val)
        grid_lines.append(
            f'    <line x1="{plot_left:.0f}" y1="{gy:.1f}" x2="{plot_right:.0f}" y2="{gy:.1f}" class="grid-line" />\n'
            f'    <text x="{plot_left - 12:.0f}" y="{gy + 3.5:.1f}" text-anchor="end" class="axis-label">{val:,}</text>'
        )
    grid_svg = "\n".join(grid_lines)

    # Clip paths & stacked columns
    clip_defs = []
    column_groups = []
    for i, item in enumerate(coords):
        bx = item["bar_x"]
        cy = item["cy"]
        prior_y = item["prior_y"]
        total_h = round(plot_bottom - cy, 1)
        prior_h = round(plot_bottom - prior_y, 1)
        delta_h = round(prior_y - cy, 1)

        if total_h <= 0:
            continue

        clip_id = f"bar-clip-{i}"
        clip_path = build_rounded_top_bar_path(bx, cy, bar_w, total_h, r=6)
        clip_defs.append(
            f'    <clipPath id="{clip_id}">\n'
            f'      <path d="{clip_path}" />\n'
            f"    </clipPath>"
        )

        delta_fill = "#1C1B18" if item["is_latest"] else "#C4BEB2"
        rects = []
        if prior_h > 0:
            rects.append(
                f'      <rect x="{bx:.1f}" y="{prior_y:.1f}" width="{bar_w:.1f}" height="{prior_h:.1f}" fill="#E6E2D8" />'
            )
        if delta_h > 0:
            rects.append(
                f'      <rect x="{bx:.1f}" y="{cy:.1f}" width="{bar_w:.1f}" height="{delta_h:.1f}" fill="{delta_fill}" />'
            )
            if not item["is_latest"]:
                rects.append(
                    f'      <rect x="{bx:.1f}" y="{cy:.1f}" width="{bar_w:.1f}" height="{delta_h:.1f}" fill="url(#ink-stipple)" />'
                )
        if prior_h > 2 and delta_h > 2:
            rects.append(
                f'      <line x1="{bx:.1f}" y1="{prior_y:.1f}" x2="{bx + bar_w:.1f}" y2="{prior_y:.1f}" stroke="#F7F5F0" stroke-width="1.5" />'
            )

        column_groups.append(
            f'    <g clip-path="url(#{clip_id})">\n'
            + "\n".join(rects)
            + "\n    </g>"
        )

    clips_svg = "\n".join(clip_defs)
    columns_svg = "\n".join(column_groups)

    # Data point markers, value labels, and X-axis labels
    node_elements = []
    for item in coords:
        cx = item["cx"]
        cy = item["cy"]
        label = escape(item["label"])
        cum_str = f"{item['cumulative']:,}"
        delta_str = f"+{item['delta']:,}"

        if item["is_latest"]:
            marker = (
                f'    <circle cx="{cx:.1f}" cy="{cy:.1f}" r="5" fill="#181715" stroke="#F7F5F0" stroke-width="2.5" />'
            )
            val_cls = "value-label value-label-latest"
            ver_cls = "version-label version-label-latest"
            delta_cls = "delta-label delta-label-latest"
        else:
            marker = (
                f'    <circle cx="{cx:.1f}" cy="{cy:.1f}" r="4" fill="#F7F5F0" stroke="#181715" stroke-width="2" />'
            )
            val_cls = "value-label"
            ver_cls = "version-label"
            delta_cls = "delta-label"

        node_elements.append(
            f"{marker}\n"
            f'    <text x="{cx:.1f}" y="{cy - 12.5:.1f}" text-anchor="middle" class="{val_cls}">{cum_str}</text>\n'
            f'    <text x="{cx:.1f}" y="291" text-anchor="middle" class="{ver_cls}">{label}</text>\n'
            f'    <text x="{cx:.1f}" y="308" text-anchor="middle" class="{delta_cls}">{delta_str}</text>'
        )
    nodes_svg = "\n".join(node_elements)

    # Latest version pill sizing (right-aligned at x = 764)
    safe_tag = escape(latest_tag)
    pill_w = max(62, int(len(latest_tag) * 7.6 + 26))
    pill_x = int(plot_right - pill_w)

    desc_summary = ", ".join(f"{p['label']} ({p['cumulative']:,})" for p in points)

    return f"""<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 {width} {height}" width="100%" height="100%" role="img" aria-labelledby="chart-title chart-desc">
  <title id="chart-title">Ferrous Reader Downloads ({total:,} total)</title>
  <desc id="chart-desc">Cumulative GitHub release downloads for Ferrous Reader: {escape(desc_summary)}.</desc>

  <defs>
    <linearGradient id="area-fade" x1="0" y1="0" x2="0" y2="1">
      <stop offset="0%" stop-color="#181715" stop-opacity="0.065" />
      <stop offset="100%" stop-color="#181715" stop-opacity="0" />
    </linearGradient>

    <pattern id="ink-stipple" width="4" height="4" patternUnits="userSpaceOnUse">
      <circle cx="2" cy="2" r="0.55" fill="#181715" fill-opacity="0.16" />
    </pattern>

{clips_svg}
  </defs>

  <style>
    .card-bg {{ fill: #F7F5F0; stroke: #E2DDD3; stroke-width: 1; }}
    .grid-line {{ stroke: #E7E3DA; stroke-width: 1; }}
    .baseline {{ stroke: #CFCAC0; stroke-width: 1.2; }}

    .brand-title {{
      font-family: "Iowan Old Style", "Georgia", "Cambria", serif;
      font-size: 13.5px;
      font-weight: 600;
      fill: #6E6A62;
    }}
    .hero-num {{
      font-family: -apple-system, BlinkMacSystemFont, "Segoe UI", Roboto, Helvetica, Arial, sans-serif;
      font-size: 28px;
      font-weight: 700;
      letter-spacing: -0.025em;
      fill: #181715;
      font-variant-numeric: tabular-nums;
    }}
    .hero-unit {{
      font-size: 14px;
      font-weight: 400;
      letter-spacing: 0;
      fill: #7A766E;
    }}
    .pill-text {{
      font-family: -apple-system, BlinkMacSystemFont, "Segoe UI", Roboto, Helvetica, Arial, sans-serif;
      font-size: 11.5px;
      font-weight: 600;
      letter-spacing: 0.01em;
      fill: #F7F5F0;
    }}
    .legend-text {{
      font-family: -apple-system, BlinkMacSystemFont, "Segoe UI", Roboto, Helvetica, Arial, sans-serif;
      font-size: 11px;
      font-weight: 500;
      fill: #6E6A62;
    }}
    .axis-label {{
      font-family: -apple-system, BlinkMacSystemFont, "Segoe UI", Roboto, Helvetica, Arial, sans-serif;
      font-size: 11px;
      font-weight: 500;
      fill: #8A857C;
      font-variant-numeric: tabular-nums;
    }}
    .value-label {{
      font-family: -apple-system, BlinkMacSystemFont, "Segoe UI", Roboto, Helvetica, Arial, sans-serif;
      font-size: 11.5px;
      font-weight: 600;
      fill: #4A4843;
      font-variant-numeric: tabular-nums;
      paint-order: stroke;
      stroke: #F7F5F0;
      stroke-width: 4px;
      stroke-linejoin: round;
    }}
    .value-label-latest {{
      font-size: 12.5px;
      font-weight: 700;
      fill: #181715;
    }}
    .version-label {{
      font-family: -apple-system, BlinkMacSystemFont, "Segoe UI", Roboto, Helvetica, Arial, sans-serif;
      font-size: 12px;
      font-weight: 600;
      fill: #3E3C37;
    }}
    .version-label-latest {{
      font-weight: 700;
      fill: #181715;
    }}
    .delta-label {{
      font-family: -apple-system, BlinkMacSystemFont, "Segoe UI", Roboto, Helvetica, Arial, sans-serif;
      font-size: 10.5px;
      font-weight: 500;
      fill: #8A857C;
      font-variant-numeric: tabular-nums;
    }}
    .delta-label-latest {{
      font-weight: 600;
      fill: #181715;
    }}
  </style>

  <!-- Card Surface -->
  <rect x="0.5" y="0.5" width="{width - 1}" height="{height - 1}" rx="16" class="card-bg" />

  <!-- Header -->
  <g>
    <text x="36" y="42" class="brand-title">Ferrous Reader</text>
    <text x="36" y="73" class="hero-num">{total:,} <tspan class="hero-unit">downloads</tspan></text>

    <!-- Active Release Pill -->
    <g transform="translate({pill_x}, 29)">
      <rect x="0" y="0" width="{pill_w}" height="24" rx="12" fill="#181715" />
      <text x="{pill_w / 2:.1f}" y="16" text-anchor="middle" class="pill-text">{safe_tag}</text>
    </g>

    <!-- Minimal Legend (right-aligned to plot_right=764) -->
    <g transform="translate(0, 71)">
      <rect x="652" y="-8" width="9" height="9" rx="2.5" fill="#1C1B18" />
      <text x="666" y="0" class="legend-text">New</text>

      <rect x="706" y="-8" width="9" height="9" rx="2.5" fill="#E6E2D8" stroke="#D5D0C5" stroke-width="0.75" />
      <text x="764" y="0" text-anchor="end" class="legend-text">Previous</text>
    </g>
  </g>

  <!-- Y-Axis Grid -->
  <g>
{grid_svg}
    <text x="{plot_left - 12:.0f}" y="{plot_bottom + 3.5:.1f}" text-anchor="end" class="axis-label">0</text>
  </g>

  <!-- Subtle Area Wash -->
  <path d="{area_d}" fill="url(#area-fade)" />

  <!-- Stacked Columns -->
  <g>
{columns_svg}
  </g>

  <!-- Baseline -->
  <line x1="{plot_left:.0f}" y1="{plot_bottom:.1f}" x2="{plot_right:.0f}" y2="{plot_bottom:.1f}" class="baseline" />

  <!-- Trend Curve -->
  <path d="{curve_d}" fill="none" stroke="#F7F5F0" stroke-width="3.6" stroke-linecap="round" stroke-linejoin="round" />
  <path d="{curve_d}" fill="none" stroke="#181715" stroke-width="2.1" stroke-linecap="round" stroke-linejoin="round" />

  <!-- Data Points & Labels -->
  <g>
{nodes_svg}
  </g>
</svg>
"""


def generate_badge_svg(total):
    """Generate a Shields.io-style flat-square SVG badge for total downloads."""
    label = "downloads"
    value = f"{total:,}"
    # Approximate character widths at 11px Verdana/DejaVu Sans for crisp layout
    label_w = 69
    value_w = max(35, int(round(len(value) * 7.2 + 12)))
    total_w = label_w + value_w
    label_x = (label_w * 10) // 2
    value_x = (label_w * 10) + (value_w * 10) // 2
    label_text_len = (label_w - 10) * 10
    value_text_len = (value_w - 10) * 10
    aria = escape(f"{label}: {value}")

    return f"""<svg xmlns="http://www.w3.org/2000/svg" width="{total_w}" height="20" role="img" aria-label="{aria}">
  <title>{aria}</title>
  <g shape-rendering="crispEdges">
    <rect width="{label_w}" height="20" fill="#555"/>
    <rect x="{label_w}" width="{value_w}" height="20" fill="#8C1D18"/>
  </g>
  <g fill="#fff" text-anchor="middle" font-family="Verdana,Geneva,DejaVu Sans,sans-serif" text-rendering="geometricPrecision" font-size="110">
    <text x="{label_x}" y="140" textLength="{label_text_len}" transform="scale(.1)">{label}</text>
    <text x="{value_x}" y="140" textLength="{value_text_len}" transform="scale(.1)">{escape(value)}</text>
  </g>
</svg>
"""


def main():
    repo_root = Path(__file__).resolve().parent.parent
    target_svg = repo_root / "assets" / "downloads-graph.svg"
    target_badge = repo_root / "assets" / "downloads-badge.svg"

    print(f"Fetching GitHub releases for {REPO}...")
    try:
        releases = fetch_releases()
    except Exception as e:
        print(f"Error fetching releases: {e}", file=sys.stderr)
        sys.exit(1)

    data = compute_milestones(releases)
    summary = ", ".join(f"{p['label']}=+{p['delta']}" for p in data["points"])
    print(f"Calculated metrics: Total={data['total']}, Latest={data['latest_tag']} ({summary})")

    new_svg = generate_svg(data)
    target_svg.write_text(new_svg, encoding="utf-8")
    print(f"Updated {target_svg} successfully.")

    new_badge = generate_badge_svg(data["total"])
    target_badge.write_text(new_badge, encoding="utf-8")
    print(f"Updated {target_badge} successfully.")


if __name__ == "__main__":
    main()
