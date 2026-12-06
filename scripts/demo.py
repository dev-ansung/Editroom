#!/usr/bin/env python3
"""Plays a paced edit in a running Editroom over MCP, for recording a demo of the Inspector at work.

Each edit leaves its clip selected, so the Inspector shows what changed. Start a screen recording of the
Editroom window, then run:

    python3 scripts/demo.py --video A.mov --photo B.jpg [--video2 C.mov] [--pace 1.0]

It opens a new project tab, so the open one is left alone.
"""
import argparse
import json
import os
import sys
import time
import urllib.request

URL = os.environ.get("EDITROOM_URL", "http://127.0.0.1:47920/mcp")


class Client:
    def __init__(self, name):
        self.sid = None
        self.next_id = 1
        self._post({"jsonrpc": "2.0", "id": 0, "method": "initialize",
                    "params": {"protocolVersion": "2025-06-18", "capabilities": {},
                               "clientInfo": {"name": name, "version": "1"}}})
        self._post({"jsonrpc": "2.0", "method": "notifications/initialized"}, expect=False)

    def _post(self, body, expect=True):
        headers = {"Content-Type": "application/json", "Accept": "application/json, text/event-stream"}
        if self.sid:
            headers["Mcp-Session-Id"] = self.sid
        req = urllib.request.Request(URL, json.dumps(body).encode(), headers)
        try:
            with urllib.request.urlopen(req, timeout=600) as resp:
                self.sid = resp.headers.get("Mcp-Session-Id") or self.sid
                raw = resp.read().decode()
        except OSError as e:
            sys.exit(f"Cannot reach Editroom at {URL} ({e}). Open Editroom and retry.")
        if not expect:
            return None
        if raw.lstrip().startswith("data:") or "\ndata:" in raw:
            raw = [line[5:] for line in raw.splitlines() if line.startswith("data:")][-1]
        return json.loads(raw)

    def call(self, tool, args=None):
        self.next_id += 1
        res = self._post({"jsonrpc": "2.0", "id": self.next_id, "method": "tools/call",
                          "params": {"name": tool, "arguments": args or {}}})["result"]
        text = res["content"][0].get("text", "")
        if res.get("isError"):
            sys.exit(f"{tool} {json.dumps(args)}: {text}")
        try:
            return json.loads(text)
        except ValueError:
            return text


def added_id(out, track=None):
    items = out["added"] if isinstance(out, dict) else out
    items = items if isinstance(items, list) else [items]
    return next(c["id"] for c in items if track is None or c.get("track") == track)


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--video", required=True, help="A video, ideally portrait, for the background fill.")
    ap.add_argument("--photo", required=True, help="A photo for the keyframed push and tilt.")
    ap.add_argument("--video2", help="A second video to end on, after a dissolve.")
    ap.add_argument("--pace", type=float, default=1.0, help="Multiplies every pause (default 1.0).")
    ap.add_argument("--name", default="Demo", help="The name on the agent's cursor.")
    a = ap.parse_args()

    def beat(seconds):
        time.sleep(seconds * a.pace)

    er = Client(a.name)
    er.call("new_project", {"width": 1920, "height": 1080, "fps": 30})
    paths = [os.path.abspath(p) for p in (a.video, a.photo, a.video2) if p]
    media = {m["path"]: m["id"] for m in er.call("import_media", {"paths": paths})["imported"]}
    video, photo = media[paths[0]], media[paths[1]]
    beat(2)

    v1 = added_id(er.call("add_clip", {"asset_id": video, "track": "V1", "start": 0, "duration": 5}), "V1")
    er.call("playback", {"action": "seek", "time": 2})
    beat(2.5)
    er.call("set_effects", {"clip_id": v1, "background_fill": {"blur": 50, "dim": 25}})
    beat(3)
    er.call("set_grade", {"clip_ids": [v1], "look": "Golden hour", "look_intensity": 0.7, "exposure": 0.2, "saturation": 15})
    beat(3)

    p1 = added_id(er.call("add_clip", {"asset_id": photo, "track": "V1", "start": 5, "duration": 5}), "V1")
    er.call("playback", {"action": "seek", "time": 7})
    beat(2)
    er.call("set_transition", {"clip_id": p1, "kind": "dissolve", "duration": 0.8})
    beat(2.5)
    er.call("set_effects", {"clip_id": p1, "background_fill": {"blur": 60, "dim": 30}})
    beat(2.5)
    er.call("set_transform", {"clip_id": p1, "keyframes": [
        {"time": 0, "scale": 1.0, "rotation": -3},
        {"time": 2.5, "scale": 1.25, "x": 0.05, "rotation": 0},
        {"time": 5, "scale": 1.5, "x": 0.1, "y": -0.05, "rotation": 3}]})
    beat(3)

    t = added_id(er.call("add_title", {"text": "Editroom", "start": 0.5, "duration": 4}))
    er.call("playback", {"action": "seek", "time": 2})
    er.call("set_title_style", {"clip_id": t, "font": "Helvetica", "size": 150, "x": 0.5, "y": 0.8, "letter_spacing": 20,
                                "shadow": True, "shadow_blur": 24, "animation_in": "rise", "animation_out": "drop"})
    beat(3)

    end = 10
    if a.video2:
        v2 = added_id(er.call("add_clip", {"asset_id": media[paths[2]], "track": "V1", "start": 10, "duration": 4}), "V1")
        er.call("set_transition", {"clip_id": v2, "kind": "dipToBlack", "duration": 0.8})
        er.call("set_effects", {"clip_id": v2, "background_fill": {"blur": 50, "dim": 25}})
        end = 14
        beat(2.5)

    er.call("playback", {"action": "seek", "time": 0})
    er.call("playback", {"action": "play"})
    beat(end + 0.5)
    er.call("playback", {"action": "pause"})


if __name__ == "__main__":
    main()
