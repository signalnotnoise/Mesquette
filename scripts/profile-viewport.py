#!/usr/bin/python3
"""Sample a running Mesquette Mac viewport. Requires MQ_SESSION_FILE."""
import argparse
import json
import os
from pathlib import Path
import statistics
import subprocess
import time
import urllib.request


def call(name, **args):
    data = json.dumps(dict(jsonrpc="2.0", id=1, method="tools/call",
                           params=dict(name=name, arguments=args))).encode()
    token = Path(os.environ["MQ_SESSION_FILE"]).read_text().strip()
    request = urllib.request.Request("http://127.0.0.1:8765/mcp", data, {
        "Authorization": "Bearer " + token, "Content-Type": "application/json"})
    with urllib.request.urlopen(request, timeout=15) as response:
        reply = json.load(response)
    if "error" in reply:
        raise RuntimeError(reply["error"])
    result = reply["result"]
    body = result["content"][0]["text"]
    if result.get("isError"):
        raise RuntimeError(body)
    return json.loads(body)


def size():
    view = call("getViewportSize")
    return {k: view[k] for k in ("width", "height")}


def sample(seconds, output):
    viewport = call("getViewportSize")
    scene = call("getScene")
    context = {k: scene.get(k) for k in ("camera", "surface", "environment", "timeOfDay", "lightStrength")}
    start = time.monotonic()
    rows = []
    while time.monotonic() - start < seconds:
        stats = call("getRendererStats")
        rows.append(dict(seconds=time.monotonic() - start, **stats))
        time.sleep(0.25)
    end = call("getViewportSize")
    if scene.get("camera") != call("getScene").get("camera"):
        raise RuntimeError("Camera changed during sampling")
    if viewport != end:
        raise RuntimeError("Viewport changed during sampling")
    fps = sorted(row["fps"] for row in rows if row["fps"] is not None)
    memory = [row["memoryBytes"] for row in rows if row["memoryBytes"] is not None]
    if not fps:
        raise RuntimeError("No presented FPS available. Check viewport visibility and playback.")
    output.write_text(json.dumps(dict(viewport=viewport, scene=context, endViewport=end, samples=rows), indent=2))
    return dict(viewport=viewport, samples=len(fps), medianFPS=statistics.median(fps),
                lowFPS=fps[0], highFPS=fps[-1], splats=rows[-1]["splatCount"],
                meshes=rows[-1]["meshCount"], peakBytes=max(memory, default=None))


def collect_diagnostics(args):
    # Keep profiler overhead out of the FPS series, at the same drawable size.
    pid = subprocess.check_output(["lsof", "-t", "-nP", "-iTCP:8765", "-sTCP:LISTEN"], text=True).strip()
    if not pid.isdigit():
        raise RuntimeError("Expected one MCP listener")
    if args.cpu_sample:
        subprocess.run(["sample", pid, str(min(10, args.seconds)), "-file",
                        str(args.output / "cpu.txt")], check=True)
        with (args.output / "memory.txt").open("w") as out:
            subprocess.run(["vmmap", "-summary", pid], stdout=out, check=True)
    if args.trace:
        trace = str(args.output / "profile.trace")
        subprocess.run(["xcrun", "xctrace", "record", "--template", args.trace, "--attach", pid,
                        "--time-limit", f"{args.seconds}s", "--output", trace], check=True)
        subprocess.run(["xcrun", "xctrace", "export", "--input", trace, "--toc",
                        "--output", str(args.output / "tables.xml")], check=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("output", type=Path, help="New directory for the report")
    parser.add_argument("--pixels", nargs=2, type=int, metavar=("WIDTH", "HEIGHT"))
    parser.add_argument("--seconds", type=int, default=30)
    parser.add_argument("--repeats", type=int, default=3)
    parser.add_argument("--compare-sky", action="store_true",
                        help="Temporarily replace lit Earth ground with sky for paired samples")
    parser.add_argument("--trace", choices=["Game Performance", "Metal System Trace"])
    parser.add_argument("--cpu-sample", action="store_true",
                        help="Collect a separate CPU stack sample and memory map after FPS sampling")
    args = parser.parse_args()
    if args.seconds < 1 or args.repeats < 1:
        parser.error("seconds and repeats must be positive")
    original = size()
    target = dict(zip(("width", "height"), args.pixels)) if args.pixels else original
    if args.compare_sky:
        scene = call("getScene")
        if scene.get("surface") != "ground" or not scene.get("skybox") or scene.get("environment") != "earth":
            parser.error("Comparison requires Earth ground with skybox enabled")
        if scene.get("dayCycle"):
            parser.error("Disable day cycling for comparable lighting")
    args.output.mkdir(mode=0o700, parents=True, exist_ok=False)
    report = {}
    try:
        if target != original:
            call("resizeViewport", **target)
        if size() != target:
            raise RuntimeError("Requested viewport size unavailable")
        for i in range(args.repeats):
            modes = ["ground", "sky"] if args.compare_sky else ["current"]
            for mode in (reversed(modes) if i % 2 else modes):
                if args.compare_sky:
                    call("setGaussianEnvironment", surface=mode)
                time.sleep(1)  # Exclude the previous rolling FPS window.
                if size() != target:
                    raise RuntimeError("Viewport changed after layout")
                key = f"{mode}-{i+1}"
                report[key] = sample(args.seconds, args.output / (key + ".json"))
                print(key, report[key], flush=True)
                (args.output / "summary.json").write_text(json.dumps(report, indent=2))
        if args.trace or args.cpu_sample:
            if args.compare_sky:
                call("setGaussianEnvironment", surface="ground")
            collect_diagnostics(args)
    finally:
        try:
            if args.compare_sky:
                call("setGaussianEnvironment", surface="ground")
        finally:
            if target != original and size() != original:
                call("resizeViewport", **original)


if __name__ == "__main__":
    main()
