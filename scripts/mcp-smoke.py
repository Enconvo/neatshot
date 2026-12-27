#!/usr/bin/python3
"""End-to-end check of NeatShot's MCP server with a real stdio client.

Run on the Mac with NeatShot installed, after turning on Settings › Automation › "Allow AI assistants and the command
line" (and "Allow screen recording from AI assistants" for --record):

  mcp-smoke.py [--app /Applications/NeatShot.app] [--record] [--interactive] [--out DIR]

It launches `NeatShot --mcp` the way Claude Desktop does, negotiates the protocol, lists the tools, and calls each
read-only tool plus capture_screenshot, pin_image, copy_to_clipboard and get_recording_status; the returned images are
written to DIR (default: a new temporary folder). --interactive also asks you to select an area and runs a scrolling
capture of the frontmost window. Then it runs the same through the command line (`NeatShot --cli`).
Exits non-zero on the first failure.
"""
import argparse
import base64
import json
import os
import select
import subprocess
import sys
import tempfile
import threading
import time


class Client:
    def __init__(self, executable):
        self.process = subprocess.Popen([executable, "--mcp"], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                                        stderr=subprocess.PIPE, bufsize=0)
        self.next_id = 0
        self.stderr = []
        self.buffer = bytearray()
        threading.Thread(target=lambda: self.stderr.extend(self.process.stderr), daemon=True).start()

    def send(self, message):
        self.process.stdin.write((json.dumps(message) + "\n").encode())
        self.process.stdin.flush()

    def request(self, method, params=None, timeout=200):
        self.next_id += 1
        message = {"jsonrpc": "2.0", "id": self.next_id, "method": method}
        if params is not None:
            message["params"] = params
        self.send(message)
        deadline = time.time() + timeout
        while time.time() < deadline:
            if b"\n" not in self.buffer:
                ready, _, _ = select.select([self.process.stdout], [], [], max(0, deadline - time.time()))
                if not ready:
                    break
                chunk = os.read(self.process.stdout.fileno(), 65536)
                if not chunk:
                    raise RuntimeError("the server closed stdout; stderr: " + b"".join(self.stderr).decode(errors="replace"))
                self.buffer.extend(chunk)
                continue
            line, _, remainder = self.buffer.partition(b"\n")
            self.buffer = bytearray(remainder)
            response = json.loads(line)
            if response.get("id") == self.next_id:
                if "error" in response:
                    raise RuntimeError(f"{method} failed: {response['error']}")
                return response["result"]
        raise RuntimeError(f"{method} timed out")

    def call(self, name, arguments=None, expect_error=False):
        started = time.time()
        result = self.request("tools/call", {"name": name, "arguments": arguments or {}})
        text = "\n".join(block.get("text", "") for block in result["content"] if block["type"] == "text")
        images = [block for block in result["content"] if block["type"] == "image"]
        status = "error" if result.get("isError") else "ok"
        print(f"  {name}: {status} in {time.time() - started:.2f}s, {len(images)} image(s)")
        if result.get("isError") != expect_error:
            raise RuntimeError(f"{name}: unexpected {status}: {text}")
        return text, images

    def close(self):
        self.process.stdin.close()
        try:
            return self.process.wait(timeout=40)
        except subprocess.TimeoutExpired:
            self.process.kill()
            return -1


def save(images, folder, name):
    for index, block in enumerate(images):
        extension = "jpg" if block["mimeType"] == "image/jpeg" else "png"
        path = os.path.join(folder, f"{name}-{index}.{extension}")
        with open(path, "wb") as file:
            file.write(base64.b64decode(block["data"]))
        print(f"    wrote {path}")


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--app", default="/Applications/NeatShot.app")
    parser.add_argument("--record", action="store_true", help="also record the main display for 3 seconds")
    parser.add_argument("--interactive", action="store_true", help="also capture an area you select, and a scrolling capture")
    parser.add_argument("--out", default=None)
    args = parser.parse_args()
    executable = os.path.join(args.app, "Contents/MacOS/NeatShot")
    folder = args.out or tempfile.mkdtemp(prefix="neatshot-mcp-")
    os.makedirs(folder, exist_ok=True)

    client = Client(executable)
    info = client.request("initialize", {"protocolVersion": "2025-06-18", "capabilities": {},
                                         "clientInfo": {"name": "mcp-smoke", "version": "1.0"}})
    print("initialize:", info["protocolVersion"], info["serverInfo"])
    assert info["protocolVersion"] == "2025-06-18" and set(info["capabilities"]) == {"tools"}
    client.send({"jsonrpc": "2.0", "method": "notifications/initialized"})
    client.request("ping")
    tools = [tool["name"] for tool in client.request("tools/list")["tools"]]
    print("tools:", ", ".join(tools))

    text, _ = client.call("list_displays")
    displays = json.loads(text)["displays"]
    print("    displays:", [(d["id"], d["name"], d["frame"]) for d in displays])
    text, _ = client.call("list_windows")
    windows = json.loads(text)["windows"]
    print(f"    {len(windows)} windows; first: {windows[0] if windows else None}")
    assert not any(w["app"] == "NeatShot" for w in windows), "NeatShot's own windows must not be listed"

    text, images = client.call("capture_screenshot", {"target": "screen", "max_dimension": 1024})
    shot = json.loads(text)
    print("    saved:", shot.get("path"), shot.get("pixel_width"), "x", shot.get("pixel_height"))
    assert max(shot["returned_width"], shot["returned_height"]) <= 1024 and os.path.exists(shot["path"])
    save(images, folder, "screen")
    if windows:
        # The largest window: small ones (popovers, launcher panels) can close before the capture.
        window = max(windows, key=lambda w: w["frame"]["width"] * w["frame"]["height"])
        _, images = client.call("capture_screenshot", {"target": "window", "window_id": window["id"], "format": "jpeg",
                                                       "save_to_history": False})
        save(images, folder, "window")
    _, images = client.call("capture_screenshot", {"target": "region", "x": displays[0]["frame"]["x"] + 50,
                                                   "y": displays[0]["frame"]["y"] + 50, "width": 400, "height": 300,
                                                   "save_to_history": False})
    save(images, folder, "region")

    text, _ = client.call("recognize_text", {"capture_id": shot["capture_id"]})
    print("    text:", text[:120].replace("\n", " | "))
    text, _ = client.call("recognize_text", {"target": "screen", "include_boxes": True})
    print("    blocks on screen:", len(json.loads(text)["blocks"]))
    text, _ = client.call("read_qr_codes", {"target": "screen"})
    print("    QR codes:", json.loads(text)["count"])
    text, _ = client.call("list_recent_captures", {"limit": 3})
    print("    recent:", [c["id"] for c in json.loads(text)["captures"]])
    _, images = client.call("get_capture", {"capture_id": shot["capture_id"], "max_dimension": 512})
    save(images, folder, "get-capture")
    client.call("capture_screenshot", {"target": "window", "window_id": 1}, expect_error=True)
    shot_file = os.path.join(folder, "screen-0.png")
    if os.path.exists(shot_file):
        text, _ = client.call("recognize_text", {"file_path": shot_file})
        print("    text in file:", text[:80].replace("\n", " | "))
    text, _ = client.call("pin_image", {"capture_id": shot["capture_id"]})
    print("    pinned:", text.replace("\n", " "))
    text, _ = client.call("copy_to_clipboard", {"capture_id": shot["capture_id"]})
    print("    copied:", text.replace("\n", " "))
    text, _ = client.call("get_recording_status")
    print("    recording status:", json.loads(text)["state"])

    if args.interactive:
        print("    select an area on screen (or press Esc to cancel)…")
        text, images = client.call("capture_area_interactive", {"timeout_seconds": 60})
        print("    area:", json.loads(text).get("capture_id"))
        save(images, folder, "area")
        print("    scrolling the window under the pointer…")
        text, images = client.call("scrolling_capture", {"max_seconds": 20})
        print("    scrolled:", json.loads(text).get("path"))
        save(images, folder, "scroll")

    if args.record:
        text, _ = client.call("start_screen_recording", {"target": "screen", "microphone": False, "system_audio": False})
        print("    recording:", text.replace("\n", " "))
        time.sleep(3)
        text, _ = client.call("stop_screen_recording")
        recording = json.loads(text)
        print("    video:", recording["path"], recording.get("duration_seconds"), "s")
        assert os.path.exists(recording["path"])
        text, _ = client.call("get_video_edit", {"capture_id": recording["capture_id"]})
        edit = json.loads(text)
        text, _ = client.call("set_video_edit", {"capture_id": recording["capture_id"], "expected_revision": edit["revision"],
                                                 "edit": {"look": {"aspect": "square", "framing": "fill"}}})
        assert json.loads(text)["edit"]["look"]["framing"] == "fill"
        text, _ = client.call("export_recording", {"capture_id": recording["capture_id"], "resolution": "720p"})
        exported = json.loads(text)["path"]
        assert os.path.getsize(exported) > 100

    status = client.close()
    print("helper exit status:", status)

    # The command line, through the same connection and handlers.
    def cli(*arguments, expect=0):
        result = subprocess.run([executable, "--cli", *arguments], capture_output=True, text=True, cwd=folder, timeout=300)
        print(f"neatshot {' '.join(arguments)} -> {result.returncode}: {result.stdout.strip()[:120]} {result.stderr.strip()[:120]}")
        assert result.returncode == expect, f"neatshot {' '.join(arguments)} exited with {result.returncode}"
        return result.stdout
    cli("version")
    assert len(json.loads(cli("displays", "--json"))["displays"]) == len(displays)
    cli("windows")
    path = cli("capture", "screen", "-o", "cli-screen.png", "--no-history").strip()
    assert path == os.path.join(os.path.realpath(folder), "cli-screen.png") or os.path.exists(path), path
    cli("ocr", "cli-screen.png")
    cli("history", "--limit", "3")
    cli("record", "status")
    if args.record:
        current = json.loads(cli("record", "edit", "--capture", recording["capture_id"], "--json"))
        patch_path = os.path.join(folder, "video-edit.json")
        with open(patch_path, 'w') as patch:
            json.dump({"look": {"aspect": "vertical", "framing": "fill"}}, patch)
        cli("record", "edit", "--capture", recording["capture_id"], "--set", patch_path, "--if-revision", current["revision"])
        exported = cli("record", "export", "--capture", recording["capture_id"], "-o", "cli-edited.mp4", "--resolution", "720p").strip()
        assert os.path.getsize(exported) > 100
    cli("capture", "moon", expect=2)

    print("images in", folder)
    return 0 if status == 0 else 1


if __name__ == "__main__":
    try:
        sys.exit(main())
    except Exception as error:  # Reported as a failed smoke test.
        print("FAIL:", error, file=sys.stderr)
        sys.exit(1)
