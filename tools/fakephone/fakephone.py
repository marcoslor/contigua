#!/usr/bin/env python3
"""fakephone - a protocol-faithful fake Contigua phone (protocol v2).

Runs the docs/PROTOCOL.md v2 flow over TLS 1.3: its own self-signed P-256
identity, no resumption, framing byte-identical to v1. The pairing material —
the §4 code — derives from the REAL TLS exporter via
pyOpenSSL's export_keying_material (the same RFC 8446 §7.5 formula both stacks
run), so the code on the fakephone's screen equals the Mac's. It advertises
over mDNS via the macOS `dns-sd` CLI and produces real H.264 out of ffmpeg
(one process per window stream). It is the reference server the macOS app and
the Android server are tested against, so the wire format here is the contract.

Precondition: TLS 1.3 needs OpenSSL 3 (the system `python3` links LibreSSL
2.8/3.3, which has no TLS 1.3), and the phone-style permissive client-cert
trust needs pyOpenSSL. Start fakephone with a TLS-capable interpreter —
check-e2e.sh reads `PD_FAKE_TLS_PYTHON`; a wrong interpreter exits 3 with the
hint.

Usage:
    python3.11 fakephone.py --port 0 --auto-allow --events /tmp/ev.jsonl
"""

import argparse
import base64
import enum
import errno
import hashlib
import hmac
import json
import mimetypes
import os
import queue
import random
import re
import select
import shutil
import signal
import socket
import ssl
import stat
import struct
import subprocess
import sys
import tempfile
import threading
import time
import uuid
import zlib

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import proto  # noqa: E402  (codec + the shared v2 TLS identity helpers)
import paths  # noqa: E402  (the path layer: RELIABLE/ACK, pings, switches)

tls_guard = proto.tls_guard
make_identity = proto.make_identity
identity_paths = proto.identity_paths
tls_server_session = proto.tls_server_session

FFMPEG = os.environ.get("FFMPEG") or shutil.which("ffmpeg") or "/opt/homebrew/bin/ffmpeg"
DNS_SD = "/usr/bin/dns-sd"

SERVICE_TYPE = "_contigua._tcp"
DEVICE_MODEL = "FakePhone"
SCREEN_W, SCREEN_H, SCREEN_DPI = 1080, 2340, 450
BATTERY = 87
FRAME_RATE = 60

# The real phone bounds every path socket's kernel queue (Server.serve calls
# TcpNotSentLowat): at most 16 KiB of unsent bytes, so a slow link backs up in
# the phone's own send queue where its priority rules apply, not in the kernel.
# TCP_NOTSENT_LOWAT is Linux's tcp.h option 25 (absent from Python's socket
# module); a kernel without it keeps today's behaviour, and macOS refuses it
# exactly as the phone's own apply tolerates.
TCP_NOTSENT_LOWAT = 25
NOTSENT_LOWAT_BYTES = 16 * 1024

# Backpressure: at most ~250 ms of delta frames pending per stream (60 fps).
MAX_BULK_BYTES = 1024 * 1024  # the phone's SendQueue bulk bound
MAX_PENDING_DELTA = 15
LOW_PENDING_DELTA = 4

FAKE_DEBUG = os.environ.get("FAKE_DEBUG")

# A 1x1 opaque PNG: what --pull-clip image answers with by default.
FAKE_PULL_PNG = bytes.fromhex(
    "89504e470d0a1a0a0000000d49484452000000010000000108060000001f"
    "15c4890000000d49444154789c63504858f01f0003e402207b860edc0000"
    "000049454e44ae426082")

# The counters the NFR checks read (docs/NFR.md): a write is a request that
# changes what the phone stores or shows (a file write/move/delete, the
# clipboard, a drop, an APK, a link, a media command, a notification action);
# input is every event a person's pointer, keys or a control's action sends
# (touch/scroll/key/hover frames, nav, text). Read-only flows (lists, icons,
# window open/close, files list/stat/read, pause/resume, media state) are in
# neither set.
WRITE_TYPES = frozenset([
    "clip.set", "link.open", "link.navigate", "apk.install", "apk.cancel",
    "drop.start", "drop.cancel", "clip.image.start", "clip.image.end",
    "clip.image.abort", "fs.share", "fs.write", "fs.move", "fs.delete", "fs.mkdir",
    "fs.setAttrs", "media.command", "media.choose", "notify.action",
    "notify.dismiss", "notify.enable", "notify.open", "notify.snooze", "phone.dnd",
    "phone.ringer", "phone.hotspot", "phone.volume", "phone.ring", "phone.ring.stop", "window.launch",
    "task.continue", "task.release", "clip.enable", "page.enable",
])

# A control's action (Back/Home/Recents, typing) is input, not a write: the
# frozen-mode checks read it to prove a control reached the phone only when it
# was allowed to.
INPUT_TYPES = frozenset(["nav", "text"])

def dbg(message):
    if FAKE_DEBUG:
        sys.stderr.write("fakephone: %s\n" % message)
        sys.stderr.flush()


def set_notsent_lowat(sock, limit=NOTSENT_LOWAT_BYTES):
    """Linux TCP_NOTSENT_LOWAT: 0 when set, the kernel's errno when it is not.

    An optional socket option on the phone too (a kernel that refuses it changes
    nothing), so a refusal is a return value, never an exception.
    """
    try:
        sock.setsockopt(socket.IPPROTO_TCP, TCP_NOTSENT_LOWAT, limit)
        return 0
    except OSError as exc:
        return exc.errno or -1


def configure_socket(sock):
    """The real phone's Server.serve socket setup, before TLS: no Nagle and a
    16 KiB cap on the kernel's unsent bytes, so the app's send queue is where
    the backlog shows up in a rig run."""
    try:
        sock.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
    except OSError:
        pass
    return set_notsent_lowat(sock)

DEFAULT_STATE = os.path.expanduser("~/.contigua-fakephone.json")

# `multi` is what the phone's `apps` reply says about a second instance
# (WIN-24): Chrome's launcher is `singleInstancePerTask` and declares the
# multi-instance property, so it is the one app that opens several windows; the
# rest declare one.
APPS = [
    {"pkg": "com.android.settings", "label": "Settings",
     "activity": "com.android.settings/.Settings"},
    {"pkg": "com.whatsapp", "label": "WhatsApp",
     "activity": "com.whatsapp/.Main"},
    {"pkg": "com.android.chrome", "label": "Chrome", "multi": True,
     "activity": "com.android.chrome/com.google.android.apps.chrome.Main"},
    {"pkg": "com.spotify.music", "label": "Spotify",
     "activity": "com.spotify.music/.MainActivity"},
    {"pkg": "com.android.camera2", "label": "Camera",
     "activity": "com.android.camera2/com.android.camera.CameraLauncher"},
    {"pkg": "com.google.android.gm", "label": "Gmail",
     "activity": "com.google.android.gm/.ConversationListActivityGmail"},
    {"pkg": "com.android.dialer", "label": "Phone",
     "activity": "com.android.dialer/.main.impl.MainActivity"},
    {"pkg": "com.google.android.apps.messaging", "label": "Messages",
     "activity": "com.google.android.apps.messaging/.ui.ConversationListActivity"},
    {"pkg": "com.google.android.apps.maps", "label": "Maps",
     "activity": "com.google.android.apps.maps/com.google.android.maps.MapsActivity"},
    {"pkg": "com.android.vending", "label": "Play Store",
     "activity": "com.android.vending/.AssetBrowserActivity"},
    {"pkg": "org.telegram.messenger", "label": "Telegram",
     "activity": "org.telegram.messenger/.DefaultIcon"},
    {"pkg": "com.google.android.youtube", "label": "YouTube",
     "activity": "com.google.android.youtube/.HomeActivity"},
    {"pkg": "com.android.gallery3d", "label": "Gallery",
     "activity": "com.android.gallery3d/.app.GalleryActivity"},
]

# Packages the phone has no icon for: like the real phone, it answers `icon`
# with an empty png.
NO_ICON_PKGS = set()

_EXTRA_LABELS = [
    "Authenticator", "Calculator", "Calendar", "Clock", "Contacts", "Drive", "Files", "Fitbit", "Keep Notes",
    "RootlessJamesDSP", "Netflix", "Slack", "Signal", "Uber", "Waze", "Wallet", "Weather", "Zoom",
    "Duolingo", "Notion", "Podcasts", "Reddit", "Shizuku", "Translate", "Tuner",
]


# The notifications the phone posts once the Mac opts in, and the media session
# that shows in the Mac's Now Playing (docs/design/notify.md). The titles/texts
# are markers the e2e check greps every log for to prove they never leave the
# wire; the event log carries ids, package names and lengths only.
NOTIFY_POSTS = [
    {"id": "pd-n1", "pkg": "com.android.settings",
     "title": "pd-notify-title-1", "text": "pd-notify-text-1"},
    {"id": "pd-n2", "pkg": "com.whatsapp",
     "title": "pd-notify-title-2", "text": "pd-notify-text-2"},
]
NOTIFY_REMOVE = "pd-n2"
# NOTIFY-22 (docs/specs/notifications.md): one picture post and one picture-less
# post for an app whose icon the fake serves. Sent a few seconds after
# notify.enable so the Mac has cached the app's icon from the app list.
NOTIFY_BADGE_POSTS = [
    {"id": "pd-b1", "pkg": "com.whatsapp", "title": "pd-notify-title-20",
     "text": "pd-notify-text-20", "image": "good"},
    {"id": "pd-b2", "pkg": "com.whatsapp", "title": "pd-notify-title-21",
     "text": "pd-notify-text-21"},
]
NOTIFY_BADGE_DELAY = 4.0

# Part 2 shapes (docs/design/notify.md): a reply-capable chat, two buttons, an
# ongoing service notification, a sign-in code and a package for the mute test.
# The code in pd-a4 is a fake fixture; no log ever carries text.
NOTIFY_SHAPES = [
    {"id": "pd-a1", "pkg": "com.whatsapp", "title": "pd-notify-title-3", "text": "pd-notify-text-3",
     "actions": [{"i": 0, "title": "Mark as read"}, {"i": 1, "title": "Reply", "reply": True}]},
    {"id": "pd-a2", "pkg": "com.android.settings", "title": "pd-notify-title-4", "text": "pd-notify-text-4",
     "actions": [{"i": 0, "title": "Mark as read"}, {"i": 1, "title": "Archive"}]},
    {"id": "pd-a3", "pkg": "com.android.settings", "title": "pd-notify-title-5", "text": "pd-notify-text-5",
     "ongoing": True},
    {"id": "pd-a4", "pkg": "com.whatsapp", "title": "pd-notify-title-6",
     "text": "pd-notify-text-6 code 482913"},
    {"id": "pd-a5", "pkg": "com.slack", "app": "Slack", "title": "pd-notify-title-7", "text": "pd-notify-text-7",
     "channel": "00112233445566aa", "channelName": "pd-notify-kind"},
    {"id": "pd-a6", "pkg": "com.slack", "app": "Slack", "title": "pd-notify-title-8", "text": "pd-notify-text-8",
     "held": True},
]
# The fake reply the e2e sends; only its length is ever recorded.
NOTIFY_REPLY_INDEX = 1
NOTIFY_REPLY_TEXT = "pd-reply-1"

# NOTIFY-19 (docs/specs/notifications.md): one key posted ten times, the first
# alerting and the nine updates not — what a phone sends for a progress bar,
# a download or a timer that only moves. The text changes each tick; the wire's
# `alert` flag is the decision the Mac must obey. Markers for the privacy grep.
NOTIFY_QUIET_ID = "pd-q1"
NOTIFY_QUIET_POSTS = 10
NOTIFY_QUIET_INTERVAL = 0.8
# The hold case (NOTIFY-19): an app re-posts 100 ms after its first post (to add
# an action or an icon) inside the Mac's 300 ms hold, with alert:false because
# nothing changed. The one banner that reaches Notification Center must present.
NOTIFY_HOLD_ID = "pd-q2"
NOTIFY_HOLD_GAP = 0.1
# NOTIFY-19 (r3): a first post with alert:false is added quietly, not presented.
NOTIFY_QUIET_ADD_ID = "pd-q3"
# Row 6 (NOTIFY-19): a download whose bar moves; the last post drops the bar.
NOTIFY_PROGRESS_ID = "pd-p1"
NOTIFY_PROGRESS_TICKS = 5

# NOTIFY-20 (docs/specs/notifications.md): a child of a group, its summary (which
# a fixed phone does not forward while the child is active), a summary with no
# children, and a child that arrives after that summary (the phone takes the
# summary away first). `group` on the wire is 64 bits of SHA-256 over the
# package and the Android key, never the key itself (privacy).
NOTIFY_GROUP_CHILD = {"id": "pd-g1", "pkg": "com.whatsapp", "groupKey": "pd-group-alpha",
                      "title": "pd-notify-title-13", "text": "pd-notify-text-13"}
NOTIFY_GROUP_SUMMARY = {"id": "pd-g2", "pkg": "com.whatsapp", "groupKey": "pd-group-alpha",
                        "title": "pd-notify-title-14", "text": "pd-notify-text-14", "summary": True}
NOTIFY_LONE_SUMMARY = {"id": "pd-g3", "pkg": "com.whatsapp", "groupKey": "pd-group-bravo",
                       "title": "pd-notify-title-15", "text": "pd-notify-text-15", "summary": True}
NOTIFY_LATE_CHILD = {"id": "pd-g4", "pkg": "com.whatsapp", "groupKey": "pd-group-bravo",
                     "title": "pd-notify-title-16", "text": "pd-notify-text-16"}
NOTIFY_GROUP_INTERVAL = 0.9

# Part 2b (docs/design/notify.md): pictures and Android 16 Live Updates. The
# picture is a generated 160x120 test card (nobody's content); only its mime,
# size and dimensions ever reach a log. `image: "bad"` sends an oversized one
# the Mac must refuse while still showing the banner.
NOTIFY_IMAGE = {
    "mime": "image/jpeg",
    "w": 160,
    "h": 120,
    "data": base64.b64decode(
        "/9j/4AAQSkZJRgABAQAAAQABAAD/2wBDAAYEBQYFBAYGBQYHBwYIChAKCgkJChQODwwQFxQY"
        "GBcUFhYaHSUfGhsjHBYWICwgIyYnKSopGR8tMC0oMCUoKSj/2wBDAQcHBwoIChMKChMoGhYa"
        "KCgoKCgoKCgoKCgoKCgoKCgoKCgoKCgoKCgoKCgoKCgoKCgoKCgoKCgoKCgoKCgoKCj/wAAR"
        "CAB4AKADASIAAhEBAxEB/8QAHwAAAQUBAQEBAQEAAAAAAAAAAAECAwQFBgcICQoL/8QAtRAA"
        "AgEDAwIEAwUFBAQAAAF9AQIDAAQRBRIhMUEGE1FhByJxFDKBkaEII0KxwRVS0fAkM2JyggkK"
        "FhcYGRolJicoKSo0NTY3ODk6Q0RFRkdISUpTVFVWV1hZWmNkZWZnaGlqc3R1dnd4eXqDhIWG"
        "h4iJipKTlJWWl5iZmqKjpKWmp6ipqrKztLW2t7i5usLDxMXGx8jJytLT1NXW19jZ2uHi4+Tl"
        "5ufo6erx8vP09fb3+Pn6/8QAHwEAAwEBAQEBAQEBAQAAAAAAAAECAwQFBgcICQoL/8QAtREA"
        "AgECBAQDBAcFBAQAAQJ3AAECAxEEBSExBhJBUQdhcRMiMoEIFEKRobHBCSMzUvAVYnLRChYk"
        "NOEl8RcYGRomJygpKjU2Nzg5OkNERUZHSElKU1RVVldYWVpjZGVmZ2hpanN0dXZ3eHl6goOE"
        "hYaHiImKkpOUlZaXmJmaoqOkpaanqKmqsrO0tba3uLm6wsPExcbHyMnK0tPU1dbX2Nna4uPk"
        "5ebn6Onq8vP09fb3+Pn6/9oADAMBAAIRAxEAPwDgqKKK+5PlAooooAKKKKACiiigAooooAKK"
        "KKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiig"
        "AooooAKKKKACirmnXkFp5nn6daXu7GPPaUbMZ6bHXr756Vc/tey/6F3Sv+/l1/8AHqlya6fk"
        "NJPqY9FbH9r2X/Qu6V/38uv/AI9R/a9l/wBC7pX/AH8uv/j1LmfZ/h/mPlXf8zHorY/tey/6"
        "F3Sv+/l1/wDHqP7Xsv8AoXdK/wC/l1/8eo5n2f4f5hyrv+Zj0Vsf2vZf9C7pX/fy6/8Aj1H9"
        "r2X/AELulf8Afy6/+PUcz7P8P8w5V3/Mx6K2P7Xsv+hd0r/v5df/AB6j+17L/oXdK/7+XX/x"
        "6jmfZ/h/mHKu/wCZj0Vsf2vZf9C7pX/fy6/+PUf2vZf9C7pX/fy6/wDj1HM+z/D/ADDlXf8A"
        "Mx6K2P7Xsv8AoXdK/wC/l1/8eo/tey/6F3Sv+/l1/wDHqOZ9n+H+Ycq7/mY9FbH9r2X/AELu"
        "lf8Afy6/+PVT1G8gu/L8jTrSy25z5DSnfnHXe7dPbHWmpN9PyE0u5ToooqhBRRRQBc06PT5P"
        "M/tK6u7fGNnkWyzbuuc5kTHb1/Crn2fw/wD9BPVf/BdH/wDH6x6Klxb6/kNNLobH2fw//wBB"
        "PVf/AAXR/wDx+j7P4f8A+gnqv/guj/8Aj9Y9FLlfd/h/kPmXb8zY+z+H/wDoJ6r/AOC6P/4/"
        "R9n8P/8AQT1X/wAF0f8A8frHoo5X3f4f5BzLt+ZsfZ/D/wD0E9V/8F0f/wAfo+z+H/8AoJ6r"
        "/wCC6P8A+P1j0Ucr7v8AD/IOZdvzNj7P4f8A+gnqv/guj/8Aj9H2fw//ANBPVf8AwXR//H6x"
        "6KOV93+H+Qcy7fmbH2fw/wD9BPVf/BdH/wDH6Ps/h/8A6Ceq/wDguj/+P1j0Ucr7v8P8g5l2"
        "/M2Ps/h//oJ6r/4Lo/8A4/R9n8P/APQT1X/wXR//AB+seijlfd/h/kHMu35mx9n8P/8AQT1X"
        "/wAF0f8A8fqnqMenx+X/AGbdXdxnO/z7ZYdvTGMSPnv6fjVOimotdfyE2uwUUUVQgooooAKK"
        "KKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiig"
        "AooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKK"
        "KKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooAKKKKACiiigAooooA//2Q==",
    ),
}
NOTIFY_MEDIA_POSTS = [
    {"id": "pd-m1", "pkg": "com.whatsapp", "title": "pd-notify-title-8",
     "text": "pd-notify-text-8", "image": "good", "removeAfter": 8},
    {"id": "pd-m2", "pkg": "com.whatsapp", "title": "pd-notify-title-9",
     "text": "pd-notify-text-9", "image": "bad"},
    {"id": "pd-l1", "pkg": "com.uber", "title": "pd-notify-title-10",
     "text": "pd-notify-text-10", "live": {"progress": 0.1, "chip": "4 min"}, "tick": True},
    {"id": "pd-l2", "pkg": "com.uber", "title": "pd-notify-title-11",
     "text": "pd-notify-text-11", "live": {"chrono": "future", "countDown": True}},
]
NOTIFY_IMAGE_MAX = 200 * 1024
NOTIFY_LIVE_INTERVAL = 2.0
NOTIFY_LIVE_TICKS = 5

# ISS-5/NOTIFY-1: a rejoin after an outage. The first enable posts two live
# rows; the fake's own state then moves (one row's progress, the other row
# ended) with nothing sent, the case where the frames were lost while the wire
# was down. A later enable answers with the active set: each row's current
# state quietly, then `notify.snapshot` naming what is still active.
NOTIFY_REJOIN_POSTS = [
    {"id": "pd-r1", "pkg": "com.uber",
     "title": "pd-notify-title-30", "text": "pd-notify-text-30",
     "live": {"progress": 0.2, "chip": "4 min"}},
    {"id": "pd-r2", "pkg": "com.google.android.youtube",
     "title": "pd-notify-title-31", "text": "pd-notify-text-31",
     "live": {"chrono": "future", "countDown": True}},
]
NOTIFY_REJOIN_MOVE_AFTER = 5.0
NOTIFY_REJOIN_PROGRESS = 0.9

NOTIFY_MEDIA_STATE = {"playing": True, "pkg": "com.spotify.music", "title": "Fake Song",
                      "artist": "Fake Artist", "album": "Fake Album", "durationMs": 30000,
                      "positionMs": 0, "rate": 1.0}

# "Media part 2" (v0.2 #9, docs/design/notify.md): two playing apps, a seekable
# position, an absolute volume and artwork. The two rows are what the Mac's
# "Playing on phone" submenu should list; the title/artist/album are markers the
# e2e greps every log for to prove they never leave the wire, and the artwork is
# the same generated test card the notification picture uses.
MEDIA_SESSION_ROWS = [
    {"key": "s1", "pkg": "com.spotify.music", "app": "Spotify", "playing": True},
    {"key": "s2", "pkg": "com.google.android.youtube", "app": "YouTube", "playing": False},
]
MEDIA_TITLE = "pd-media-title-9"
MEDIA_ARTIST = "pd-media-artist-9"
MEDIA_ALBUM = "pd-media-album-9"
MEDIA_DURATION_MS = 30_000
MEDIA_MAX_VOLUME = 15



# `hold-first-frame`'s wait: past the Mac's open bound (MCP-41, 10 s).
HOLD_FIRST_FRAME_S = 12.0


def mode_on(args, name):
    """A settle, close or tree flag (B1's `--never-settle`, `--settle-loading`,
    `--ignore-ui-settle`, `--close-on-back`; B2/B3's `--tree-variant`, B6's `--keyboard`,
    `--relabel`; `hold-first-frame` is the mode file's only), from the
    command line or, with
    `--mode-file`, from that file's words as each request arrives: one e2e run
    switches modes without restarting the phone (plan T5, suite_act)."""
    if getattr(args, name, False):
        return True
    path = getattr(args, "mode_file", None)
    if not path:
        return False
    try:
        with open(path) as handle:
            words = handle.read().split()
    except OSError:
        return False
    return name.replace("_", "-") in words

def mode_value(args, name, choices):
    """A valued mode (`--type-refuse CODE`), from the command line or, with
    `--mode-file`, from a `type-refuse=CODE` word in that file as each request
    arrives (plan T13, suite_type); a value outside `choices` counts as unset."""
    value = getattr(args, name, None)
    if value:
        return value
    path = getattr(args, "mode_file", None)
    if not path:
        return None
    try:
        with open(path) as handle:
            words = handle.read().split()
    except OSError:
        return None
    prefix = name.replace("_", "-") + "="
    for word in words:
        if word.startswith(prefix) and word[len(prefix):] in choices:
            return word[len(prefix):]
    return None


class FakeMedia(object):
    """The fake phone's Now Playing (docs/design/notify.md "Media part 2"): the
    session list, the chosen one, its position and its absolute volume. Every
    command it receives is logged by the event log (numbers and keys only)."""

    def __init__(self):
        self.rows = [dict(row) for row in MEDIA_SESSION_ROWS]
        self.chosen = self.rows[0]["key"]
        self.position = 0
        self.volume = 8
        self.playing = True
        self.art_sent_for = None
        self.art_sends = 0

    def current(self):
        return next(row for row in self.rows if row["key"] == self.chosen)

    def _playing(self):
        row = self.current()
        return bool(self.playing and row["playing"])

    def state(self):
        row = self.current()
        return {
            "t": "media.state", "playing": self._playing(), "pkg": row["pkg"],
            "key": row["key"], "title": MEDIA_TITLE, "artist": MEDIA_ARTIST,
            "album": MEDIA_ALBUM, "durationMs": MEDIA_DURATION_MS,
            "positionMs": self.position, "rate": 1.0 if self._playing() else 0.0,
            "canSeek": True, "volume": self.volume, "volumeMax": MEDIA_MAX_VOLUME,
        }

    def older_state(self):
        """What a phone that predates "Media part 2" sends: today's shape."""
        return {
            "t": "media.state", "playing": True, "pkg": "com.spotify.music",
            "title": MEDIA_TITLE, "artist": MEDIA_ARTIST, "album": MEDIA_ALBUM,
            "durationMs": MEDIA_DURATION_MS, "positionMs": self.position, "rate": 1.0,
        }

    def sessions_message(self):
        return {"t": "media.sessions", "list": [dict(row) for row in self.rows],
                "chosen": self.chosen}

    def art_message(self):
        return {"t": "media.art", "key": self.chosen, "mime": NOTIFY_IMAGE["mime"],
                "w": NOTIFY_IMAGE["w"], "h": NOTIFY_IMAGE["h"],
                "data": base64.b64encode(NOTIFY_IMAGE["data"]).decode("ascii")}


# The phone's zen modes (docs/design/focus.md): the wire names and their real
# Settings.Global.zen_mode values, kept here so the fake applies the same
# restore rule as ZenControl.
ZEN_MODES = {"off": 0, "priority": 1, "none": 2, "alarms": 3}
ZEN_NAMES = {code: name for name, code in ZEN_MODES.items()}


RINGER_MODES = {"silent": 0, "vibrate": 1, "normal": 2}


class FakeRinger(object):
    """The fake phone's ringer mode (docs/design/controls.md). A real phone at
    API 36 refuses a ringer change while DND is on, because that can end an
    "alarms" DND; the fake keeps the same rule."""

    def __init__(self, supported=True):
        self.supported = supported
        self.mode = "normal"

    def apply_from_mac(self, name, dnd):
        if not self.supported:
            return "unsupported"
        if name not in RINGER_MODES:
            return "bad_request"
        if dnd != "off":
            return "dnd_on"
        self.mode = name
        return None


class FakeHotspot(object):
    """The fake phone's hotspot (docs/PROTOCOL.md "Personal Hotspot"). It only
    remembers on or off; the name and password it sends are made up."""

    SSID = "Fake hotspot"
    PASSPHRASE = "fake-passphrase"

    def __init__(self, supported=True, fails=False):
        self.supported = supported
        self.fails = fails
        self.on = False
        self.share = None


class FakeVolume(object):
    """The fake phone's music stream volume (docs/PROTOCOL.md "Volume")."""

    def __init__(self, level=6, maximum=15, supported=True):
        self.supported = supported
        self.maximum = max(1, maximum)
        self.level = max(0, min(level, self.maximum))

    def apply_from_mac(self, level):
        """One `phone.volume`; None on success, else the error code."""
        if not self.supported:
            return "unsupported"
        if not isinstance(level, int) or isinstance(level, bool):
            return "bad_request"
        self.level = max(0, min(level, self.maximum))
        return None


class FakeZen(object):
    """The fake phone's DND setting plus the setByMac memory: the restore rule
    never turns off a DND the person set themselves."""

    def __init__(self, person=None, supported=True):
        self.supported = supported
        self.mode = ZEN_MODES[person] if person else ZEN_MODES["off"]
        # The mode Contigua turned on, or None when the DND is the person's.
        self.set_by_mac = None

    def name(self):
        return ZEN_NAMES[self.mode]

    def apply_from_mac(self, name):
        """Applies one phone.dnd mode (the phone's restore rule)."""
        code = ZEN_MODES[name]
        if code == ZEN_MODES["off"]:
            if self.set_by_mac is not None and self.mode == self.set_by_mac:
                self.mode = ZEN_MODES["off"]
            self.set_by_mac = None
        elif self.mode == code and self.set_by_mac == code:
            pass  # already ours (a reconnect must not re-apply it)
        elif self.mode != ZEN_MODES["off"]:
            self.set_by_mac = None  # the person's own DND: leave it alone
        else:
            self.mode = code
            self.set_by_mac = code

    def person_sets(self, name):
        """The person changed DND on the phone themselves (docs/design/focus.md):
        their mode stands and Contigua no longer owns it, so the next Mac
        command is not mistaken for a restore of Contigua's own DND."""
        self.mode = ZEN_MODES[name]
        self.set_by_mac = None



def revised_apps(apps, drops, adds):
    """The app list after an install and an uninstall (`--apps-revise`): the
    Mac's reconcile-on-app-list check. `adds` are PKG=LABEL."""
    out = [a for a in apps if a["pkg"] not in drops]
    known = {a["pkg"] for a in out}
    for spec in adds:
        pkg, _, label = spec.partition("=")
        if not pkg or not label or pkg in known:
            continue
        out.append({"pkg": pkg, "label": label, "activity": "%s/.Main" % pkg})
        known.add(pkg)
    return sorted(out, key=lambda a: a["label"].lower())


def add_demo_apps(count, no_icon_every):
    """Grow APPS to `count` entries (screenshots of a full grid); every
    `no_icon_every`-th app of the whole list gets no icon."""
    index = 0
    while len(APPS) < count:
        label = _EXTRA_LABELS[index % len(_EXTRA_LABELS)]
        if index >= len(_EXTRA_LABELS):
            label = "%s %d" % (label, index // len(_EXTRA_LABELS) + 1)
        pkg = "demo.%s" % label.lower().replace(" ", "")
        APPS.append({"pkg": pkg, "label": label, "activity": "%s/.Main" % pkg})
        index += 1
    if no_icon_every > 0:
        for position, app in enumerate(sorted(APPS, key=lambda a: a["label"].lower())):
            if position % no_icon_every == no_icon_every - 1:
                NO_ICON_PKGS.add(app["pkg"])


# --- tiny 5x7 bitmap font (ffmpeg here has no drawtext; we render our own) ---
_GLYPHS = {
    "A": ".###./#...#/#...#/#####/#...#/#...#/#...#",
    "B": "####./#...#/#...#/####./#...#/#...#/####.",
    "C": ".####/#..../#..../#..../#..../#..../.####",
    "D": "####./#...#/#...#/#...#/#...#/#...#/####.",
    "E": "#####/#..../#..../####./#..../#..../#####",
    "F": "#####/#..../#..../####./#..../#..../#....",
    "G": ".###./#...#/#..../#.###/#...#/#...#/.###.",
    "H": "#...#/#...#/#...#/#####/#...#/#...#/#...#",
    "I": "#####/..#../..#../..#../..#../..#../#####",
    "J": "..###/...#./...#./...#./...#./#..#./.##..",
    "K": "#...#/#..#./#.#../##.../#.#../#..#./#...#",
    "L": "#..../#..../#..../#..../#..../#..../#####",
    "M": "#...#/##.##/#.#.#/#.#.#/#...#/#...#/#...#",
    "N": "#...#/##..#/#.#.#/#..##/#...#/#...#/#...#",
    "O": ".###./#...#/#...#/#...#/#...#/#...#/.###.",
    "P": "####./#...#/#...#/####./#..../#..../#....",
    "Q": ".###./#...#/#...#/#...#/#.#.#/#..#./.##.#",
    "R": "####./#...#/#...#/####./#.#../#..#./#...#",
    "S": ".####/#..../#..../.###./....#/....#/####.",
    "T": "#####/..#../..#../..#../..#../..#../..#..",
    "U": "#...#/#...#/#...#/#...#/#...#/#...#/.###.",
    "V": "#...#/#...#/#...#/#...#/#...#/.#.#./..#..",
    "W": "#...#/#...#/#...#/#.#.#/#.#.#/##.##/#...#",
    "X": "#...#/#...#/.#.#./..#../.#.#./#...#/#...#",
    "Y": "#...#/#...#/.#.#./..#../..#../..#../..#..",
    "Z": "#####/....#/...#./..#../.#.../#..../#####",
    "0": ".###./#...#/#..##/#.#.#/##..#/#...#/.###.",
    "1": "..#../.##../..#../..#../..#../..#../.###.",
    "2": ".###./#...#/....#/...#./..#../.#.../#####",
    "3": "#####/...#./..#../...#./....#/#...#/.###.",
    "4": "...#./..##./.#.#./#..#./#####/...#./...#.",
    "5": "#####/#..../####./....#/....#/#...#/.###.",
    "6": "..##./.#.../#..../####./#...#/#...#/.###.",
    "7": "#####/....#/...#./..#../.#.../.#.../.#...",
    "8": ".###./#...#/#...#/.###./#...#/#...#/.###.",
    "9": ".###./#...#/#...#/.####/....#/...#./.##..",
    "=": "...../#####/...../#####/...../...../.....",
    "-": "...../...../...../#####/...../...../.....",
    ".": "...../...../...../...../...../.##../.##..",
    ":": "...../.##../.##../...../.##../.##../.....",
    "/": "....#/...#./...#./..#../.#.../.#.../#....",
    " ": "...../...../...../...../...../...../.....",
}
FONT = {}
for _ch, _rows in _GLYPHS.items():
    FONT[_ch] = [row.replace("#", "1").replace(".", "0") for row in _rows.split("/")]
GLYPH_W, GLYPH_H = 5, 7


def _png(width, height, rows):
    """Encode 8-bit RGB scanlines (list of bytearray) as a PNG."""
    raw = bytearray()
    for row in rows:
        raw.append(0)
        raw += bytes(row)

    def chunk(typ, data):
        return (struct.pack(">I", len(data)) + typ + data +
                struct.pack(">I", zlib.crc32(typ + data) & 0xFFFFFFFF))

    ihdr = struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0)
    return (b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", ihdr) +
            chunk(b"IDAT", zlib.compress(bytes(raw), 9)) + chunk(b"IEND", b""))


def _png_rgba(width, height, rows):
    """Encode 8-bit RGBA scanlines (a layer keeps around its transparent corners)."""
    raw = bytearray()
    for row in rows:
        raw.append(0)
        raw += bytes(row)

    def chunk(typ, data):
        return (struct.pack(">I", len(data)) + typ + data +
                struct.pack(">I", zlib.crc32(typ + data) & 0xFFFFFFFF))

    ihdr = struct.pack(">IIBBBBB", width, height, 8, 6, 0, 0, 0)
    return (b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", ihdr) +
            chunk(b"IDAT", zlib.compress(bytes(raw), 9)) + chunk(b"IEND", b""))


def render_text_png(text, width, height, fg, bg, scale=None):
    """Render uppercase text centered on a solid background.

    ffmpeg 8 here ships without drawtext, so the harness draws its own glyphs
    with a hand-rolled 5x7 bitmap font. Falls back to a plain colour block if
    the text cannot fit.
    """
    text = "".join(ch.upper() if ch.upper() in FONT else " " for ch in text)
    if scale is None:
        by_height = (height - 4) // GLYPH_H
        by_width = (width - 4) // max(1, (GLYPH_W + 1) * len(text)) if text else 1
        scale = max(1, min(by_height, by_width)) if text else 1
    fg_rows = []
    for rows in (FONT.get(ch, FONT[" "]) for ch in text):
        fg_rows.append(rows)
    text_w = max(0, len(text) * (GLYPH_W + 1) - 1) * scale
    text_h = GLYPH_H * scale
    x0 = max(0, (width - text_w) // 2)
    y0 = max(0, (height - text_h) // 2)

    canvas = [bytearray(bytes(bg) * width) for _ in range(height)]
    for i, rows in enumerate(fg_rows):
        for gy in range(GLYPH_H):
            line = rows[gy]
            for gx in range(GLYPH_W):
                if line[gx] == "1":
                    px = x0 + (i * (GLYPH_W + 1) + gx) * scale
                    py = y0 + gy * scale
                    for dy in range(scale):
                        if py + dy >= height:
                            break
                        row = canvas[py + dy]
                        for dx in range(scale):
                            if px + dx >= width:
                                break
                            off = (px + dx) * 3
                            row[off:off + 3] = bytes(fg)
    return _png(width, height, canvas)


# --- the crispness pattern (ISS-39) ----------------------------------------
# A still, deterministic picture at the stream's own pixels: 1 px black/white
# line pairs on both axes and a block of small text at known positions. It is
# fed to the encoder unchanged, so a lossless PNG + its region map is the
# ground truth the Mac's drawn pixels are measured against.
CRISP_TEXT = "PDCRISP42"
CRISP_REGIONS = {
    "vertical": (40, 40, 256, 64),
    "horizontal": (40, 120, 64, 256),
}


def crisp_text_rect(width, height, scale=2):
    """The text block's rect: 5x7 glyphs, six columns per character."""
    text_w = max(0, len(CRISP_TEXT) * (GLYPH_W + 1) - 1) * scale
    text_h = GLYPH_H * scale
    return (max(0, (width - text_w) // 2), max(0, (height - text_h) // 2), text_w, text_h)


def render_crisp_png(width, height):
    """The crispness pattern and the rects the metric measures.

    White ground, black 1 px line pairs (vertical then horizontal), and the
    fixed marker text; every position is in the stream's pixels, so the same
    size always draws the same picture.
    """
    white = bytes((255, 255, 255))
    black = bytes((0, 0, 0))
    canvas = [bytearray(white * width) for _ in range(height)]

    def column(x, y0, y1):
        for y in range(max(0, y0), min(height, y1)):
            row = canvas[y]
            row[x * 3:x * 3 + 3] = black

    def row_line(y, x0, x1):
        if not (0 <= y < height):
            return
        row = canvas[y]
        for x in range(max(0, x0), min(width, x1)):
            row[x * 3:x * 3 + 3] = black

    vx, vy, vw, vh = CRISP_REGIONS["vertical"]
    for x in range(vx, min(width, vx + vw)):
        if (x - vx) % 2 == 0:
            column(x, vy, vy + vh)
    hx, hy, hw, hh = CRISP_REGIONS["horizontal"]
    for y in range(hy, min(height, hy + hh)):
        if (y - hy) % 2 == 0:
            row_line(y, hx, hx + hw)

    tx, ty, tw, th = crisp_text_rect(width, height)
    for index, ch in enumerate(CRISP_TEXT):
        for gy, line in enumerate(FONT.get(ch, FONT[" "])):
            for gx in range(GLYPH_W):
                if line[gx] != "1":
                    continue
                px = tx + (index * (GLYPH_W + 1) + gx) * 2
                for dy in range(2):
                    if ty + gy * 2 + dy >= height:
                        break
                    for dx in range(2):
                        if px + dx < width:
                            canvas[ty + gy * 2 + dy][(px + dx) * 3:(px + dx) * 3 + 3] = black

    regions = dict(CRISP_REGIONS)
    regions["text"] = (tx, ty, tw, th)
    return _png(width, height, canvas), regions


# Two flat-only apps (no adaptive layers) draw shaped icons, so a check can
# tell the two ways a flat icon is drawn (docs/design/dock.md §Icons): an
# opaque rounded square with a transparent margin, which covers its tile, and
# a disc on transparency, which keeps its plate. Both flat PNGs are RGBA, at
# the size the Mac asked for.
COVER_FLAT_PKG = "com.android.camera2"
COVER_FLAT_RGB = (0, 128, 96)
PLATE_FLAT_PKG = "com.android.gallery3d"
PLATE_FLAT_RGB = (200, 60, 60)


def _shape_png(size, rgb, span):
    """An RGBA canvas whose row y is opaque from span(y) = (x0, x1)."""
    clear = bytearray(b"\x00\x00\x00\x00") * size
    pixel = bytes(rgb) + b"\xff"
    rows = []
    for y in range(size):
        x0, x1 = span(y)
        if x1 < x0:
            rows.append(bytearray(clear))
        else:
            rows.append(bytearray(clear[:x0 * 4] + pixel * (x1 - x0 + 1) + clear[(x1 + 1) * 4:]))
    return _png_rgba(size, size, rows)


def render_cover_flat_png(size, rgb):
    """A rounded square with a 10 % transparent margin: covers its tile."""
    margin = size * 0.10
    radius = max(1.0, size * 0.05)
    side = size - 2 * margin

    def span(y):
        py = y + 0.5 - margin
        if py < 0 or py > side:
            return 1, 0
        dy = 0.0
        if py < radius:
            dy = radius - py
        elif py > side - radius:
            dy = py - (side - radius)
        inset = radius - (radius * radius - dy * dy) ** 0.5
        return int(margin + inset + 0.5), int(margin + side - inset)

    return _shape_png(size, rgb, span)


def render_plate_flat_png(size, rgb):
    """A disc on transparency: keeps its plate."""
    centre = (size - 1) / 2.0
    radius = size * 0.42

    def span(y):
        dy = (y + 0.5) - centre
        if abs(dy) > radius:
            return 1, 0
        half = (radius * radius - dy * dy) ** 0.5
        return int(centre - half + 0.5), int(centre + half)

    return _shape_png(size, rgb, span)


def render_disc_png(size, rgba, radius_fraction=0.32):
    """The fg layer of the fake adaptive icons: a filled disc with a white
    "plane" triangle through the centre, on a transparent canvas. With a white
    bg layer this looks like the familiar example app (white squircle, blue
    circle, white plane) and lets a check tell the layers apart: the exact
    centre is the bg colour, just off it the fg colour."""
    radius = max(1.0, size * radius_fraction)
    centre = (size - 1) / 2.0
    plane = (255, 255, 255, 255)
    x0, x1 = size * 0.34, size * 0.63
    half = size * 0.16
    canvas = []
    for y in range(size):
        row = bytearray(size * 4)
        dy = y - centre
        for x in range(size):
            dx = x - centre
            if dx * dx + dy * dy <= radius * radius:
                colour = rgba
                if x0 <= x <= x1 and abs(dy) <= half * (x1 - x) / (x1 - x0):
                    colour = plane
                off = x * 4
                row[off:off + 4] = bytes(colour)
        canvas.append(row)
    return _png_rgba(size, size, canvas)


ADAPTIVE_EVERY = 3


def is_adaptive_pkg(pkg):
    """Every 3rd app of the label list uses an adaptive icon, like most real
    launchers; the others keep their flat one so the Deck shows both kinds.
    The two shaped flat fixtures never get layers: the cover/plate check needs
    the same shape whatever --demo-apps pads the list to."""
    if pkg in (COVER_FLAT_PKG, PLATE_FLAT_PKG):
        return False
    for position, app in enumerate(sorted(APPS, key=lambda a: a["label"].lower())):
        if app["pkg"] == pkg:
            return position % ADAPTIVE_EVERY == 1
    return False


def pkg_color(pkg):
    """Deterministic, readable colour per package name."""
    digest = hashlib.md5(pkg.encode("utf-8")).digest()
    r = 64 + digest[0] % 160
    g = 64 + digest[1] % 160
    b = 64 + digest[2] % 160
    return (r, g, b)


LINK_SCHEMES = ("http", "https", "geo", "tel", "mailto")
LINK_MAX_BYTES = 8 * 1024

APK_NAME = re.compile(r"^[A-Za-z0-9._-]{1,100}$")
APK_MAX_BYTES = 1 << 30
APK_FAKE_PKG = "app.contigua.fake.installed"
DROP_NAME = re.compile(r"^[A-Za-z0-9 ._\-]{1,100}$")
DROP_TARGET = re.compile(r"^[A-Za-z][A-Za-z0-9_]*(\.[A-Za-z][A-Za-z0-9_]*)+$")
DROP_MAX_BATCH = 1000
DROP_MAX_BYTES = 200 * 1024 * 1024
# The drop's PD_FAKE_DOWNGRADE: a chunk carrying these bytes answers too_large,
# so the cap rule is testable without a 200 MiB file.
DROP_FAKE_DOWNSIZE = b"PD_FAKE_DOWNSIZE"
APK_FAKE_LABEL = "Tiny Demo"


def valid_link(raw):
    """The trimmed URL when link.open may view it (docs/design/links.md), else None."""
    if not isinstance(raw, str):
        return None
    url = raw.strip()
    if not url or len(url.encode("utf-8")) > LINK_MAX_BYTES:
        return None
    if any(c.isspace() or ord(c) < 32 or ord(c) == 127 for c in url):
        return None
    scheme, sep, rest = url.partition(":")
    if not sep or not re.fullmatch(r"[A-Za-z][A-Za-z0-9+.-]*", scheme):
        return None
    scheme = scheme.lower()
    if scheme not in LINK_SCHEMES:
        return None
    if scheme in ("http", "https"):
        if not rest.startswith("//"):
            return None
        host = re.split(r"[/?#]", rest[2:], 1)[0].rpartition("@")[2].partition(":")[0]
        if not host:
            return None
    elif not rest:
        return None
    return url


def mirror_fit(w, h, screen_w, screen_h):
    """The phone mirror's size: inside w x h at the screen's aspect, never above the screen.

    round16 floors, so taking both sides from the same scale would stretch the
    aspect by up to 15 px of the short side: a 352x752 box gave 336x752 (2.238)
    for a 1080x2340 screen (2.167, the MIRROR check). The short side floors and
    the long side follows it at the screen's aspect, which is what a mirror does;
    the window shows the little that is left as bars.
    """
    scale = min(float(w) / screen_w, float(h) / screen_h, 1.0)
    if screen_w <= screen_h:
        fit_w = round16(screen_w * scale)
        return fit_w, round16(fit_w * screen_h / screen_w)
    fit_h = round16(screen_h * scale)
    return round16(fit_h * screen_w / screen_h), fit_h


def turn_box(w, h, screen_w, screen_h):
    """A Mac window box turned to the screen's current orientation."""
    return (w, h) if (h >= w) == (screen_h >= screen_w) else (h, w)


def round16(value):
    value = int(value)
    if value < 16:
        return 16
    return value - (value % 16)


def align_down(value, align):
    """An app stream's size: the encoder's own alignment, never under 16 px."""
    value = int(value)
    align = max(1, int(align))
    if value < 16:
        return 16
    return value - (value % align)


# --- JSON Lines event log --------------------------------------------------
def redact_pairing(msg):
    """Pairing nonces, commitments and proofs never reach the event log
    (hard rule: lengths only); everything else is logged verbatim."""
    if not str(msg.get("t", "")).startswith("pair."):
        return msg
    return {k: ("<%d hex>" % len(v) if k in ("n", "c", "m") and isinstance(v, str) else v)
            for k, v in msg.items()}


def redact_event(msg):
    """The event log's privacy rule: notification and reply text never land in
    it (docs/design/notify.md). `notify.action`'s reply keeps its length only."""
    msg = redact_pairing(msg)
    if msg.get("t") == "notify.action" and isinstance(msg.get("text"), str):
        msg = dict(msg)
        msg["text"] = "<%d chars>" % len(msg["text"])
    # The test hook's chip is notification text too: its length only.
    if msg.get("t") == "notify.fake" and isinstance(msg.get("chip"), str):
        msg = dict(msg)
        msg["chip"] = "<%d chars>" % len(msg["chip"])
    return msg


class EventLog(object):
    """Writes the exact JSON Lines format other agents' tests consume."""

    def __init__(self, path):
        self._lock = threading.Lock()
        # Append mode on a file emptied here: a harness may empty the log
        # between two checks while this phone runs on, and every line still
        # lands at the new end (a plain "w" offset would leave a hole before it).
        if path:
            open(path, "w").close()
        self._fp = open(path, "a") if path else None
        self._writes = 0
        self._input = 0
        self._last_write = ""
        self._last_input = ""

    def _emit(self, obj):
        if self._fp is None:
            return
        line = json.dumps(obj, separators=(",", ":"))
        with self._lock:
            self._fp.write(line + "\n")
            self._fp.flush()

    def counters(self):
        """The cumulative NFR counters: every mutating request and every input
        event. A check reads the newest line at any point, so a flow's side
        effects are the difference between two reads."""
        return {"ev": "counters", "writes": self._writes, "input": self._input,
                "last_write": self._last_write, "last_input": self._last_input,
                "ts": time.time()}

    def emit_counters(self):
        self._emit(self.counters())

    def write(self, kind=""):
        """One mutating request reached the phone (WRITE_TYPES)."""
        self._writes += 1
        self._last_write = kind
        self._emit(self.counters())

    def input(self, kind=""):
        """One input event (touch/scroll/key/hover, nav, text) reached the phone."""
        self._input += 1
        self._last_input = kind
        self._emit(self.counters())

    def session(self, state):
        self._emit({"ev": "session", "state": state, "ts": time.time()})

    def hello(self, msg, listener=None):
        """One connection's hello: the pathstart check counts plain hellos."""
        self._emit({"ev": "hello", "v": msg.get("v"), "path": msg.get("path"),
                    "join": msg.get("join"), "plain": not bool(msg.get("join")),
                    "listener": listener, "ts": time.time()})

    def welcome(self, session):
        """The session id this phone welcomed (an id only, never a value)."""
        self._emit({"ev": "welcome", "session": session, "ts": time.time()})

    def pong(self, ts):
        """One answered app-level ping: times only, never content."""
        self._emit({"ev": "pong", "ping": ts, "at": time.time()})

    def paths(self, ports):
        self._emit({"ev": "paths", "ports": ports, "count": len(ports),
                    "ts": time.time()})

    def rel(self, path_id, seq):
        """One reliable frame's seq as received (in order, after the hub)."""
        self._emit({"ev": "rel", "path": path_id, "seq": seq, "ts": time.time()})

    def path(self, kind, path_id, current=None, **fields):
        obj = {"ev": "path", "kind": kind, "path": path_id, "current": current,
               "ts": time.time()}
        obj.update(fields)
        self._emit(obj)

    def dnd(self, mode, by_mac):
        """The phone's DND after a Mac command (mode name only, never a person)."""
        self._emit({"ev": "dnd", "mode": mode, "byMac": by_mac, "ts": time.time()})

    def ringer(self, mode):
        """The phone's ringer after a Mac command (mode name only)."""
        self._emit({"ev": "ringer", "mode": mode, "ts": time.time()})

    def hotspot(self, on, share):
        """The phone's hotspot after a Mac command (on or off, and what it shares)."""
        self._emit({"ev": "hotspot", "on": on, "share": share, "ts": time.time()})

    def volume(self, level, maximum):
        """The phone's music stream after a Mac command (level and maximum)."""
        self._emit({"ev": "volume", "level": level, "max": maximum, "ts": time.time()})

    def ring(self, seconds):
        """phone.ring (seconds) or phone.ring.stop (0); never any phone data."""
        self._emit({"ev": "ring", "seconds": seconds, "ts": time.time()})

    def tx(self, msg):
        self._emit({"ev": "tx", "msg": redact_event(msg), "ts": time.time()})

    def screen(self, state):
        """Display 0's power state changed (`state.screen`)."""
        self._emit({"ev": "screen", "state": state, "ts": time.time()})

    def panel(self, state):
        """`state.panel` changed: the mirrored panel is held off, or given back."""
        self._emit({"ev": "panel", "state": state, "ts": time.time()})

    def secure(self, state):
        """A secure surface covered or uncovered display 0 (`state.secure`)."""
        self._emit({"ev": "secure", "state": "on" if state else "off", "ts": time.time()})

    def stall(self, stream, frames):
        """--stall-after: the stream stopped sending frames with the session
        still up; the check times the window's "not live" state from here."""
        self._emit({"ev": "stall", "stream": stream, "frames": frames,
                    "ts": time.time()})

    def resume(self, stream, frames):
        """--stall-for: the stalled stream sends frames again from here (the
        window must stop saying the picture is not live)."""
        self._emit({"ev": "resume", "stream": stream, "frames": frames,
                    "ts": time.time()})

    def power_locked(self, stream):
        """--power-locked-after: the phone sent `power.locked` at the press."""
        self._emit({"ev": "power_locked", "stream": stream, "ts": time.time()})

    def still(self, stream):
        """The `still` mode word: a live stream's encoder produced no output
        buffer, so the phone sent `window.still` instead of a frame (PHONE-21)."""
        self._emit({"ev": "still", "stream": stream, "ts": time.time()})

    def rx(self, msg):
        self._emit({"ev": "rx", "msg": redact_event(msg), "ts": time.time()})
        # Every request leaves a fresh counters line, so a check that starts
        # reading after a log truncation still sees the cumulative values.
        self.emit_counters()

    def touch(self, stream, action, pointer, nx, ny):
        self._emit({"ev": "input", "kind": "touch", "stream": stream, "action": action,
                    "pointer": pointer, "nx": nx, "ny": ny, "ts": time.time()})

    def scroll(self, stream, nx, ny, h, v):
        self._emit({"ev": "input", "kind": "scroll", "stream": stream, "nx": nx, "ny": ny,
                    "h": h, "v": v, "ts": time.time()})

    def key(self, stream, action, keycode, meta):
        self._emit({"ev": "input", "kind": "key", "stream": stream, "action": action,
                    "keycode": keycode, "meta": meta, "ts": time.time()})

    def hover(self, stream, action, nx, ny):
        self._emit({"ev": "input", "kind": "hover", "stream": stream, "action": action,
                    "nx": nx, "ny": ny, "ts": time.time()})

    def frames(self, stream, n):
        """--frame-events: the stream's cumulative frame count, once a second."""
        self._emit({"ev": "frames", "stream": stream, "n": n, "ts": time.time()})

    def video_backlog(self, stream, pending, over16k):
        """A delta backlog began: [pending] frames of the stream were queued at
        once, [over16k] of them larger than one VIDEO_CHUNK. Counts only."""
        self._emit({"ev": "video_backlog", "stream": stream, "pending": pending,
                    "over16k": over16k, "ts": time.time()})

    def video_config(self, stream, w, h, codec="avc"):
        self._emit({"ev": "video", "stream": stream, "config": True,
                    "codec": codec, "w": w, "h": h, "ts": time.time()})

    def audio_config(self, codec, sample_rate, channels):
        self._emit({"ev": "audio", "config": True, "codec": codec,
                    "sampleRate": sample_rate, "channels": channels,
                    "ts": time.time()})

    def audio_wait(self, ms, ahead_bytes):
        """R4: one audio packet's enqueue → socket time and the bytes that
        were handed to the socket ahead of it (the head-of-line measure)."""
        self._emit({"ev": "audio_wait", "ms": ms, "bytes": ahead_bytes,
                    "ts": time.time()})

    def quality(self, stream, bitrate, max_fps):
        self._emit({"ev": "quality", "stream": stream, "bitrate": bitrate,
                    "maxFps": max_fps, "ts": time.time()})

    def resize_held(self, stream, ms):
        """A window.resize is received and its answer held back (--resize-delay-ms)."""
        self._emit({"ev": "resize", "held": True, "stream": stream, "ms": ms,
                    "ts": time.time()})

    def clip(self, direction, text):
        self._emit({"ev": "clip", "dir": direction, "text": text, "ts": time.time()})

    def clip_gate(self, on):
        """The Mac's `clip.enable` reached the phone."""
        self._emit({"ev": "clip", "dir": "gate", "on": on, "ts": time.time()})

    def clip_suppressed(self, length):
        """A clipboard change the phone kept to itself (gate off): a length, never the text."""
        self._emit({"ev": "clip", "dir": "suppressed", "len": length, "ts": time.time()})

    def icon(self, pkg, png_bytes, layers, px=None):
        """an icon reply: packages and lengths only (no base64 in the log)."""
        self._emit({"ev": "icon", "pkg": pkg, "bytes": png_bytes, "layers": layers,
                    "px": px, "ts": time.time()})

    def link(self, stream, url):
        self._emit({"ev": "link", "stream": stream, "url": url, "ts": time.time()})

    def navigate(self, stream, url=None, code=None):
        """`link.navigate` answered (MCP-114): the link the fake started in an
        open window, or the code it refused with."""
        event = {"ev": "navigate", "stream": stream, "ts": time.time()}
        if code is None:
            event["url"] = url
        else:
            event["code"] = code
        self._emit(event)

    def share(self, kind, value, **extra):
        event = {"ev": "share", "kind": kind, "value": value, "ts": time.time()}
        event.update(extra)
        self._emit(event)

    def apk(self, install_id, files, ok, code):
        self._emit({"ev": "apk", "id": install_id, "files": files, "ok": ok, "code": code,
                    "ts": time.time()})

    def window(self, kind, stream, code=None):
        """A window-level answer: `too_many_windows` (WIN-32) or a title change
        (WIN-28). Never the label itself: only that one changed."""
        event = {"ev": "window", "kind": kind, "stream": stream, "ts": time.time()}
        if code is not None:
            event["code"] = code
        self._emit(event)

    def task_report(self, stream, task_id, target=None):
        """`window.task` went out: the app started a task of its own (WIN-44),
        or another app's task arrived in the window (WIN-89; `target` is the
        window the phone moved it back to)."""
        event = {"ev": "window", "kind": "task.report", "stream": stream,
                 "taskId": task_id, "ts": time.time()}
        if target is not None:
            event["target"] = target
        self._emit(event)

    def adopt(self, stream, task_id):
        """`window.adopt` was answered with `started: "moved"` (WIN-46)."""
        self._emit({"ev": "window", "kind": "adopt", "stream": stream,
                    "taskId": task_id, "ts": time.time()})

    def task_continue(self, stream, mode, started):
        self._emit({"ev": "task.continue", "stream": stream, "mode": mode,
                    "started": started, "ts": time.time()})

    def task_release(self, stream, outcome):
        """`task.release` was answered (WIN-83): `moved_to_phone`,
        `cannot_return` or `no_stream`; ids and the closed token only."""
        self._emit({"ev": "window", "kind": "release", "stream": stream,
                    "outcome": outcome, "ts": time.time()})

    def clip_pull(self, seq, kind, size, **extra):
        """`clip.pull` was answered (SHARE-21): the kind and a size, never the text."""
        event = {"ev": "clip.pull", "seq": seq, "kind": kind, "size": size, "ts": time.time()}
        event.update(extra)
        self._emit(event)

    def task_front(self, seq, present):
        """`task.front` was read; only presence is recorded (no package)."""
        self._emit({"ev": "front", "seq": seq, "present": present, "ts": time.time()})

    def page_front(self, seq, stream, ok, code=None):
        """`page.front` was answered (WIN-84, PANEL-30 with no stream): the
        outcome only, never the URL or the title."""
        self._emit({"ev": "page.front", "seq": seq, "stream": stream, "ok": ok,
                    "code": code, "ts": time.time()})

    def page_state(self, on, source):
        """The page-read switch was reported (SET-DEV-27): `source` is
        `welcome` or `enable`."""
        self._emit({"ev": "page.state", "on": on, "source": source, "ts": time.time()})

    def page_seen(self, stream):
        """`page.seen` was pushed (SHARE-26, MENU-22): the stream only (None
        for the phone's own screen), never the URL or the title."""
        self._emit({"ev": "page.seen", "stream": stream, "ts": time.time()})

    def ui_tree(self, stream, nodes):
        """`ui.tree` was read: the stream and how many nodes the answer held,
        never a label (WIN-79)."""
        self._emit({"ev": "ui.tree", "stream": stream, "nodes": nodes, "ts": time.time()})

    def ui_scroll(self, stream, k, action, moved=None, code=None):
        """`ui.scroll` answered (MCP-118): the key, the action word and
        `moved`, or the code it refused with; never a label."""
        event = {"ev": "scroll", "stream": stream, "k": k, "action": action, "ts": time.time()}
        if code is None:
            event["moved"] = moved
        else:
            event["code"] = code
        self._emit(event)

    def ui_type(self, stream, characters, via=None, entry=None, code=None):
        """`ui.type` answered (MCP-109): its character count and how it typed,
        or the code it refused with; never the text (MCP-110)."""
        event = {"ev": "type", "stream": stream, "characters": characters, "ts": time.time()}
        if code is None:
            event.update({"via": via, "entry": entry})
        else:
            event["code"] = code
        self._emit(event)

    def drop(self, drop_id, files, ok, code):
        self._emit({"ev": "drop", "id": drop_id, "files": files, "ok": ok, "code": code,
                    "ts": time.time()})

    def drop_start(self, drop_id, name, target, index, count):
        """The batch fields of one `drop.start`, so a check can tell i of n."""
        self._emit({"ev": "drop.start", "id": drop_id, "name": name, "target": target,
                    "index": index, "count": count, "ts": time.time()})

    def drop_progress(self, drop_id, bytes_received):
        """Every 8 MiB a file drop has received, so a check can cut the path
        mid-file instead of guessing from wall time."""
        self._emit({"ev": "drop_progress", "id": drop_id, "bytes": bytes_received,
                    "ts": time.time()})

    def clip_image(self, direction, name, **extra):
        event = {"ev": "clipimage", "dir": direction, "name": name, "ts": time.time()}
        event.update(extra)
        self._emit(event)

    def notify(self, kind, **fields):
        """notification events the phone sent: ids, packages and lengths only,
        never the notification's title or text (privacy, docs/design/notify.md)."""
        event = {"ev": "notify", "kind": kind, "ts": time.time()}
        event.update(fields)
        self._emit(event)

    def media(self, kind, **fields):
        """media events: the command it received (action, position, level) and the
        artwork it sent (dimensions and bytes only). Never any artwork bytes."""
        event = {"ev": "media", "kind": kind, "ts": time.time()}
        event.update(fields)
        self._emit(event)

    def fs(self, kind, **fields):
        event = {"ev": "fs", "kind": kind, "ts": time.time()}
        event.update(fields)
        self._emit(event)

    def close(self):
        with self._lock:
            if self._fp is not None:
                self._fp.close()
                self._fp = None


# --- read-only phone files (docs/PROTOCOL.md "Phone files") ----------------
# Same rules as the phone's FsPaths/FsView: paths relative to the root, one
# canonical target under it, Android/ and dot-prefixed top-level entries
# refused, pages of 1000 items / 1 MiB of JSON, etag = 16 bytes of
# (ino, size, mtime).
FS_MAX_PATH = 4096
FS_MAX_COMPONENTS = 32
FS_PAGE_ITEMS = 1000
FS_PAGE_BYTES = 1 << 20
FS_CHUNK = 256 * 1024
MAX_THUMB_BYTES = 256 * 1024
FS_MAX_WRITE = 1 << 30
FS_TEMP_PREFIX = ".contigua-"
FS_TEMP_SUFFIX = ".part"


def fs_temp_name(name):
    return name.startswith(FS_TEMP_PREFIX) and name.endswith(FS_TEMP_SUFFIX) \
        and len(name) > len(FS_TEMP_PREFIX) + len(FS_TEMP_SUFFIX)


# Android's transient names (FILES-35): a file being moved into the Trash, or a
# staged delete. The real phone leaves them out at every depth; the fake must
# agree, or host checks would pass on a listing the phone would not send.
FS_TRANSIENT_PREFIXES = (".trashed-", ".pending-")


def fs_transient_name(name):
    return name.startswith(FS_TRANSIENT_PREFIXES)


def fs_visible_name(name, top):
    return not fs_temp_name(name) and not fs_transient_name(name) \
        and (not top or not (name.startswith(".") or name == "Android"))


# fs.thumb's own type check (docs/PROTOCOL.md "Thumbnails"): the fake serves a
# fixture for an image or a video name and refuses everything else.
FS_IMAGE_EXTS = {"jpg", "jpeg", "png", "webp", "gif", "bmp", "heic", "heif", "dng"}
FS_VIDEO_EXTS = {"mp4", "m4v", "mov", "mkv", "webm", "3gp", "avi"}


def fs_media_kind(path):
    ext = os.path.splitext(path)[1].lstrip(".").lower()
    if ext in FS_IMAGE_EXTS:
        return "image"
    if ext in FS_VIDEO_EXTS:
        return "video"
    return None


class FsError(Exception):
    def __init__(self, code, message=""):
        Exception.__init__(self, message or code)
        self.code = code
        self.message = message or code


class FsFake(object):
    def __init__(self, root):
        self.root = os.path.realpath(root)
        self.sweep_temps()

    def sweep_temps(self):
        """Removes a write's staging file a killed process left behind."""
        for base, _dirs, names in os.walk(self.root):
            for name in names:
                if fs_temp_name(name):
                    try:
                        os.unlink(os.path.join(base, name))
                    except OSError:
                        pass

    def resolve(self, rel):
        if rel is None:
            rel = ""
        if not isinstance(rel, str):
            raise FsError("fs_denied", "bad path")
        if rel.startswith("/"):
            raise FsError("fs_denied", "absolute path")
        if "\x00" in rel:
            raise FsError("fs_denied", "NUL in path")
        if "\\" in rel:
            raise FsError("fs_denied", "backslash in path")
        if len(rel.encode("utf-8")) > FS_MAX_PATH:
            raise FsError("fs_denied", "path too long")
        if rel == "":
            return self.root
        parts = rel.split("/")
        if len(parts) > FS_MAX_COMPONENTS:
            raise FsError("fs_denied", "too many components")
        for part in parts:
            if part in ("", ".", ".."):
                raise FsError("fs_denied", "bad component")
            if fs_temp_name(part):
                raise FsError("fs_denied", "staging name")
        if parts[0].startswith("."):
            raise FsError("fs_denied", "hidden entry")
        if parts[0] == "Android":
            raise FsError("fs_denied", "Android")
        target = os.path.realpath(os.path.join(self.root, rel))
        if target != self.root and not target.startswith(self.root + os.sep):
            raise FsError("fs_denied", "outside the root")
        return target

    def meta(self, path):
        try:
            st = os.lstat(path)
        except FileNotFoundError:
            raise FsError("fs_not_found", "no such file")
        except OSError:
            raise FsError("fs_denied", "unreadable")
        is_dir = stat.S_ISDIR(st.st_mode)
        size = 0 if is_dir else st.st_size
        etag = hashlib.sha256(
            ("%d:%d:%d" % (st.st_ino, st.st_size, st.st_mtime_ns)).encode("ascii")
        ).hexdigest()[:32]
        return {"dir": is_dir, "size": size,
                "mtime": st.st_mtime_ns // 1000000, "ino": st.st_ino, "etag": etag}

    def visible(self, path):
        """The entries a person sees: one readdir and the shared filter."""
        top = path == self.root
        try:
            names = os.listdir(path)
        except OSError:
            raise FsError("fs_denied", "unreadable directory")
        return [name for name in names if fs_visible_name(name, top)]

    def digest(self, rel):
        """FILES-35: 16 bytes of SHA-256 over `name \\0 ino \\0 size \\0 mtime
        \\n` in name-byte order; one readdir and one stat per visible entry."""
        return self.digest_path(self.resolve(rel))

    def digest_path(self, path):
        meta = self.meta(path)
        if not meta["dir"]:
            raise FsError("fs_not_found", "not a directory")
        hash = hashlib.sha256()
        for name in sorted(self.visible(path), key=lambda n: n.encode("utf-8")):
            try:
                m = self.meta(os.path.join(path, name))
            except FsError:
                continue  # deleted since the readdir
            hash.update(name.encode("utf-8"))
            hash.update(b"\x00")
            hash.update(str(m["ino"]).encode("ascii"))
            hash.update(b"\x00")
            hash.update(str(m["size"]).encode("ascii"))
            hash.update(b"\x00")
            hash.update(str(m["mtime"]).encode("ascii"))
            hash.update(b"\n")
        return hash.hexdigest()[:32]

    def list(self, rel, page):
        path = self.resolve(rel)
        meta = self.meta(path)
        if not meta["dir"]:
            raise FsError("fs_not_a_dir", "not a directory")
        names = sorted(self.visible(path))
        start = 0
        if isinstance(page, str) and page.isdigit() and int(page) < len(names):
            start = int(page)
        items, used, index = [], 0, start
        while index < len(names) and len(items) < FS_PAGE_ITEMS:
            name = names[index]
            index += 1
            try:
                m = self.meta(os.path.join(path, name))
            except FsError:
                continue  # deleted since the listing
            item = dict(m)
            item["name"] = name
            cost = len(json.dumps(item, separators=(",", ":"))) + 1
            if items and used + cost > FS_PAGE_BYTES:
                index -= 1
                break
            items.append(item)
            used += cost
        last = index >= len(names)
        return {"items": items, "page": None if last else str(index),
                "digest": self.digest_path(path) if last else None}

    def stat(self, rel):
        path = self.resolve(rel)
        meta = self.meta(path)
        item = dict(meta)
        item["name"] = "" if path == self.root else os.path.basename(path)
        return item

    def read_plan(self, rel, offset, length, etag):
        path = self.resolve(rel)
        meta = self.meta(path)
        if meta["dir"]:
            raise FsError("fs_not_a_dir", "not a directory")
        if not isinstance(offset, int) or not isinstance(length, int) \
                or offset < 0 or length < 0:
            raise FsError("fs_denied", "bad range")
        if isinstance(etag, str) and etag != meta["etag"]:
            raise FsError("fs_stale", "the file changed")
        size = meta["size"]
        if offset > size or length > size - offset:
            raise FsError("fs_denied", "range outside the file")
        return path


    # -- writes (docs/PROTOCOL.md "Phone files") ---------------------------
    def write_plan(self, rel, size, sha256, etag, exclusive=False):
        """The target and its hidden temp, or the refusal. Nothing is created."""
        if not isinstance(size, int) or size < 0:
            raise FsError("fs_denied", "no size")
        if size > FS_MAX_WRITE:
            raise FsError("fs_too_large", "over the write cap")
        if not isinstance(sha256, str) or not re.fullmatch(r"[0-9a-fA-F]{64}", sha256):
            raise FsError("fs_denied", "bad digest")
        target = self.resolve(rel)
        if target == self.root:
            raise FsError("fs_denied", "the root is not a file")
        meta = None
        try:
            meta = self.meta(target)
        except FsError as exc:
            if exc.code != "fs_not_found":
                raise
            if not os.path.isdir(os.path.dirname(target)):
                raise
        if meta is not None and meta["dir"]:
            raise FsError("fs_denied", "a directory is not a file")
        # A create never replaces what is there; a replace names the version it
        # replaces (docs/design/files.md §4).
        if exclusive or etag is None:
            if meta is not None:
                raise FsError("fs_exists", "that name is taken")
        elif etag != meta["etag"]:
            raise FsError("fs_stale", "the file changed")
        temp = os.path.join(os.path.dirname(target),
                            FS_TEMP_PREFIX + uuid.uuid4().hex + FS_TEMP_SUFFIX)
        return target, temp

    def finish_write(self, target, temp, size, sha256, etag, exclusive=False):
        """Verifies the temp, re-checks the target and renames into place."""
        try:
            if os.path.getsize(temp) != size:
                raise FsError("fs_denied", "the file arrived damaged")
            digest = hashlib.sha256()
            with open(temp, "rb") as handle:
                for block in iter(lambda: handle.read(1 << 20), b""):
                    digest.update(block)
            if digest.hexdigest() != str(sha256).lower():
                raise FsError("fs_denied", "the file arrived damaged")
            if exclusive:
                # Checked again right here: a file that appeared while the
                # bytes streamed is never replaced.
                if os.path.lexists(target):
                    raise FsError("fs_exists", "that name is taken")
            elif etag is not None:
                try:
                    meta = self.meta(target)
                except FsError:
                    raise FsError("fs_stale", "the file changed")
                if meta["dir"] or meta["etag"] != etag:
                    raise FsError("fs_stale", "the file changed")
            os.replace(temp, target)
        finally:
            if os.path.exists(temp):
                try:
                    os.unlink(temp)
                except OSError:
                    pass
        return self._item_at(target)

    def move(self, src, dst, etag):
        source = self.resolve(src)
        if source == self.root:
            raise FsError("fs_denied", "the root does not move")
        meta = self.meta(source)
        if etag is not None and etag != meta["etag"]:
            raise FsError("fs_stale", "the file changed")
        target = self.resolve(dst)
        if target == source:
            return self._item_at(target)
        if os.path.exists(target) or os.path.islink(target):
            raise FsError("fs_exists", "that name is taken")
        if meta["dir"] and target.startswith(source + os.sep):
            raise FsError("fs_denied", "a folder cannot move into itself")
        os.rename(source, target)
        return self._item_at(target)

    def delete(self, rel, recursive, etag=None):
        path = self.resolve(rel)
        if path == self.root:
            raise FsError("fs_denied", "the root does not delete")
        meta = self.meta(path)
        # Right before the delete: a change since the Mac's stat is fs_stale.
        if etag is not None and etag != meta["etag"]:
            raise FsError("fs_stale", "the file changed")
        if meta["dir"]:
            children = os.listdir(path)
            if children and not recursive:
                raise FsError("fs_denied", "the folder is not empty")
            _delete_tree(path)
        else:
            os.unlink(path)
        return meta

    def mkdir(self, rel):
        path = self.resolve(rel)
        if path == self.root or os.path.lexists(path):
            raise FsError("fs_exists", "that name is taken")
        parent = os.path.dirname(path)
        if not os.path.isdir(parent):
            raise FsError("fs_not_found", "no such folder")
        os.mkdir(path)
        return self._item_at(path)

    def set_attrs(self, rel, mtime):
        path = self.resolve(rel)
        self.meta(path)
        if isinstance(mtime, (int, float)) and mtime >= 0:
            st = os.stat(path)
            os.utime(path, ns=(st.st_atime_ns, int(mtime) * 1000000))
        return self._item_at(path)

    def _item_at(self, path):
        item = self.meta(path)
        item["name"] = "" if path == self.root else os.path.basename(path)
        return item


def _delete_tree(path):
    """Deletes a tree without following a symlink out of it."""
    if os.path.islink(path):
        os.unlink(path)
    elif os.path.isdir(path):
        for name in os.listdir(path):
            _delete_tree(os.path.join(path, name))
        os.rmdir(path)
    else:
        os.unlink(path)


class FsWatchFake(object):
    """The phone's folder watcher (docs/PROTOCOL.md "Watching").

    A real phone uses one inotify watch per folder; the fake polls the tree,
    which gives the same observable behaviour: only requested folders, a
    coalesced ``fs.changes`` with the folders whose contents moved, and nothing
    at all while the set is empty. A ``.contigua-*.part`` staging file is not
    a change. Names never reach the log: counts only.
    """

    POLL_S = 0.4

    def __init__(self, fs):
        self.fs = fs
        self.paths = []                 # wanted folders, in request order
        self.snapshots = {}
        self.lock = threading.Lock()
        self._stop = threading.Event()
        self._thread = None
        self._sink = None

    def on_changes(self, sink):
        self._sink = sink

    def watch(self, paths):
        folders = [self._folder(rel) for rel in paths]
        with self.lock:
            for rel in folders:
                if rel in self.paths:
                    continue
                self.paths.append(rel)
                self.snapshots[rel] = self._snapshot(rel)
            if self.paths and self._thread is None:
                self._stop.clear()
                self._thread = threading.Thread(target=self._run, daemon=True)
                self._thread.start()
            return len(self.paths)

    def unwatch(self, paths):
        folders = [self._folder(rel) for rel in paths]
        with self.lock:
            for rel in folders:
                if rel in self.paths:
                    self.paths.remove(rel)
                    self.snapshots.pop(rel, None)
            count = len(self.paths)
            if count == 0:
                self._stop.set()
                self._thread = None
            return count

    def close(self):
        with self.lock:
            self.paths = []
            self.snapshots = {}
            self._stop.set()
            self._thread = None

    # -- internals -------------------------------------------------------

    def _folder(self, rel):
        target = self.fs.resolve(rel)
        meta = self.fs.meta(target)
        if not meta["dir"]:
            raise FsError("fs_not_a_dir", "not a directory")
        return "" if target == self.fs.root else os.path.relpath(target, self.fs.root)

    def _snapshot(self, rel):
        try:
            target = self.fs.resolve(rel)
            with os.scandir(target) as entries:
                out = {}
                for entry in entries:
                    if fs_temp_name(entry.name):
                        continue
                    try:
                        st = entry.stat(follow_symlinks=False)
                    except OSError:
                        continue
                    out[entry.name] = (st.st_mtime_ns, st.st_size, 1 if entry.is_dir() else 0)
                return out
        except (FsError, OSError):
            return None

    def _run(self):
        while not self._stop.wait(self.POLL_S):
            with self.lock:
                paths = list(self.paths)
            changed = []
            for rel in paths:
                now = self._snapshot(rel)
                with self.lock:
                    if rel not in self.paths:
                        continue
                    if self.snapshots.get(rel) == now:
                        continue
                    self.snapshots[rel] = now
                changed.append(rel)
            if changed and self._sink is not None:
                sys.stderr.write("fakephone: changes %d\n" % len(changed))
                sys.stderr.flush()
                self._sink(changed)


def _thumb_name_hash(path):
    """A name's hash for the fake's own log/events: never the name (FILES-27)."""
    return hashlib.sha256(os.path.basename(path).encode("utf-8")).hexdigest()[:16]


def _fs_id(msg):
    value = msg.get("id")
    if isinstance(value, int) and 0 < value <= 0xFFFFFFFF:
        return value
    return None


class Store(object):
    """v2 pin state: per-Mac fingerprint pins (no shared secrets, v1 files die)."""

    def __init__(self, path):
        self.path = path
        self.lock = threading.Lock()
        self.device_id = None
        self.clients = {}
        self._load()

    def _load(self):
        try:
            with open(self.path, "r") as fp:
                data = json.load(fp)
        except (IOError, OSError, ValueError):
            data = {}
        self.device_id = data.get("id") or proto.gen_device_id()
        clients = {}
        for client_id, entry in data.get("clients", {}).items():
            # v1 entries carry a shared key and pin nothing in v2: dropped.
            if isinstance(entry, dict) and entry.get("macFp"):
                clients[client_id] = {"name": entry.get("name", "Mac"),
                                      "macFp": entry["macFp"]}
        self.clients = clients

    def save(self):
        with self.lock:
            data = {"id": self.device_id, "clients": self.clients}
            tmp = self.path + ".tmp"
            with open(tmp, "w") as fp:
                json.dump(data, fp, indent=2)
            os.replace(tmp, self.path)

    def pinned_for(self, client_id):
        entry = self.clients.get(client_id)
        if not entry:
            return None
        return entry["macFp"]

    def add_pinned_client(self, client_id, name, mac_fp_hex):
        # The slot assignment is atomic; save() owns the lock (a client is
        # never torn read-modify-write across threads by anything else).
        self.clients[client_id] = {"name": name, "macFp": mac_fp_hex}
        self.save()


# --- outgoing send queue (priority + per-stream backpressure) --------------
class Sender(object):
    def __init__(self, send, on_backlog_cleared, events=None):
        # `send` routes one framed message through the path layer (reliable
        # frames are wrapped and replayed there); the sender keeps its lanes.
        self._send = send if callable(send) else send.sendall
        self._on_backlog_cleared = on_backlog_cleared
        self._events = events
        self._json = []
        self._key = []
        self._audio = []            # (data, enqueued monotonic) — the real phone's audio lane
        self._delta = []
        self._bulk = []             # (stream, data) phone->mac bulk: FS_DATA first-ish
        self._bulk_bytes = 0
        self._bulk_cancelled = set()
        self._pending = {}          # stream -> queued delta count
        self._need_key = set()
        # Streams whose queued delta depth was already reported as a backlog.
        self._backlog_streams = set()
        # The Mac's hello `videoChunks`: only then may a large access unit be
        # split into VIDEO_CHUNK frames (R4). A Mac that does not ask gets the
        # whole VIDEO_FRAME it has always understood.
        self.video_chunks = False
        self._cv = threading.Condition()
        self._closed = False
        # R4's byte accounting: bytes handed to the socket since start. An
        # audio packet's wait is the bytes written after it was enqueued.
        self._written_bytes = 0
        self._thread = threading.Thread(target=self._run, daemon=True)
        self._thread.start()

    def _put(self, prio, stream, data):
        with self._cv:
            if self._closed:
                return False
            if prio == 2:
                if self._pending.get(stream, 0) >= MAX_PENDING_DELTA:
                    self._need_key.add(stream)
                    return False
                self._pending[stream] = self._pending.get(stream, 0) + 1
                self._delta.append((stream, data))
            elif prio == 1:
                self._key.append((stream, data))
            else:
                self._json.append((stream, data))
            self._cv.notify()
            return True

    def _backlog_sample(self, stream, current):
        """One sample of the delta backlog, taken under the queue's lock.

        Called as a delta leaves for the socket: the depth includes that frame,
        so a link stall that builds a queue of three or more >16 KiB deltas is
        reported once per episode. The check counts those episodes; it is the
        pattern R5 has to keep in order, not a wire event."""
        queued = [data for queued_stream, data in self._delta if queued_stream == stream]
        depth = len(queued) + 1
        if depth < 3:
            self._backlog_streams.discard(stream)
            return None
        if stream in self._backlog_streams:
            return None
        self._backlog_streams.add(stream)
        large = 1 if len(current) - 18 > proto.VIDEO_CHUNK_BYTES else 0
        large += sum(1 for data in queued if len(data) - 18 > proto.VIDEO_CHUNK_BYTES)
        return stream, depth, large

    def send_json(self, obj):
        return self._put(0, obj.get("stream", 0) or 0, proto.pack_json(obj, obj.get("stream", 0) or 0))

    def send_in_order(self, data):
        """A pre-framed frame on the key lane: never dropped, FIFO with other key-lane frames
        (a shared file's JSON and SHARE_DATA must not overtake each other)."""
        return self._put(1, 0, data)

    def send_config(self, stream, codec, w, h, sps_pps):
        return self._put(1, stream, proto.pack_video_config(stream, codec, w, h, sps_pps))

    def send_frame(self, stream, pts_us, flags, access_unit):
        return self._put(2, stream, proto.pack_video_frame(stream, pts_us, flags, access_unit))

    def send_audio_config(self, codec, sample_rate, channels, frame_ms, setup=b""):
        return self._put(1, 0, proto.pack_audio_config(codec, sample_rate, channels, frame_ms, setup))

    def send_audio_frame(self, pts_us, packet):
        data = proto.pack_audio_frame(pts_us, packet)
        with self._cv:
            if self._closed:
                return False
            # R4's clock starts at the enqueue, exactly as the phone's does.
            self._audio.append((data, time.monotonic(), self._written_bytes))
            self._cv.notify()
            return True

    def send_bulk(self, stream, data):
        """Phone->mac bulk data (FS_DATA and the JSON closing it): FIFO among
        itself, the lowest priority, and bounded at 1 MiB like the real phone's
        bulk lane, so the producer waits instead of buffering a file."""
        with self._cv:
            while not self._closed and self._bulk_bytes > 0 \
                    and self._bulk_bytes + len(data) > MAX_BULK_BYTES:
                self._cv.wait()
            if self._closed:
                return False
            if stream in self._bulk_cancelled:
                return False
            self._bulk.append((stream, data))
            self._bulk_bytes += len(data)
            self._cv.notify()
            return True

    def cancel_bulk(self, stream):
        """fs.cancel: drop what is queued for that read; nothing more is taken."""
        with self._cv:
            self._bulk_cancelled.add(stream)
            keep = [item for item in self._bulk if item[0] != stream]
            self._bulk_bytes = sum(len(data) for _stream, data in keep)
            self._bulk = keep
            self._cv.notify()

    def forget_stream(self, stream):
        with self._cv:
            self._pending.pop(stream, None)
            self._need_key.discard(stream)
            self._delta = [item for item in self._delta if item[0] != stream]
            self._key = [item for item in self._key if item[0] != stream]

    def _run(self):
        while True:
            backlog = None
            with self._cv:
                while not (self._json or self._key or self._audio or self._bulk or self._delta) \
                        and not self._closed:
                    self._cv.wait()
                if self._closed:
                    return
                audio = None
                if self._json:
                    stream, data = self._json.pop(0)
                elif self._key:
                    stream, data = self._key.pop(0)
                elif self._audio:
                    audio = self._audio.pop(0)
                    stream, data = 0, audio[0]
                elif self._bulk:
                    stream, data = self._bulk.pop(0)
                    self._bulk_bytes -= len(data)
                    self._cv.notify_all()
                else:
                    stream, data = self._delta.pop(0)
                    remaining = self._pending.get(stream, 1) - 1
                    self._pending[stream] = remaining
                    backlog = self._backlog_sample(stream, data)
                    if remaining <= LOW_PENDING_DELTA and stream in self._need_key:
                        self._need_key.discard(stream)
                        self._cv.release()
                        try:
                            self._on_backlog_cleared(stream)
                        finally:
                            self._cv.acquire()
            if backlog is not None and self._events is not None:
                self._events.video_backlog(*backlog)
            try:
                if audio is not None:
                    self._write_audio(audio)
                elif self.video_chunks and len(data) > 18 \
                        and (data[4] & 0xFF) == proto.TYPE_VIDEO_FRAME \
                        and len(data) - 18 > proto.VIDEO_CHUNK_BYTES:
                    self._write_video_chunks(data)
                else:
                    self._write(data)
                # The e2e cancel rule needs the write, not the enqueue: a frame
                # dropped from the queue must leave no line behind.
                if len(data) >= 9 and (data[4] & 0xFF) == proto.TYPE_FS_DATA:
                    sys.stderr.write("fakephone: fs sent id=%d %d bytes\n" % (stream, len(data) - 9))
                    sys.stderr.flush()
            except OSError:
                with self._cv:
                    self._closed = True
                    self._cv.notify_all()
                return

    def _write_audio(self, audio):
        data, enqueued, enqueued_bytes = audio
        # Bytes handed to the socket after this packet was enqueued: the R4
        # head-of-line measurement, independent of the link's rate.
        ahead = self._written_bytes - enqueued_bytes
        self._write(data)
        if self._events is not None:
            self._events.audio_wait((time.monotonic() - enqueued) * 1000.0, ahead)

    def _write(self, data):
        self._written_bytes += len(data)
        self._send(data)

    def _write_video_chunks(self, data):
        """One access unit as ≤16 KiB wire chunks, with audio between chunks.

        The real phone's queue gives audio priority over video; chunking lets
        the writer honour it inside one large frame (R4).
        """
        stream = struct.unpack_from(">I", data, 5)[0]
        pts_us, flags = struct.unpack_from(">QB", data, 9)
        for chunk in proto.split_video_frame(stream, pts_us, flags, data[18:]):
            self._write(chunk)
            self._drain_audio()

    def _drain_audio(self):
        while True:
            with self._cv:
                if not self._audio:
                    return
                audio = self._audio.pop(0)
            self._write_audio(audio)

    def close(self):
        with self._cv:
            self._closed = True
            self._cv.notify_all()


# --- paths -----------------------------------------------------------------
def paths_random_id(among):
    """An 8-hex path id unique among [among] (the Mac picks its own)."""
    while True:
        candidate = "%08x" % random.getrandbits(32)
        if candidate not in among:
            return candidate


class PathConn(object):
    """One TLS path's reader thread. All writes go through PathHub."""

    def __init__(self, session, path_id, transport):
        self.session = session
        self.path_id = path_id
        self.transport = transport
        self.reader = proto.FrameReader()
        self._thread = threading.Thread(target=self._run, daemon=True)
        self._done = False

    def start(self):
        self._thread.start()

    def stop(self):
        self._done = True
        self.transport.close()

    def _run(self):
        pending = None
        try:
            while not self._done and not self.session._ending:
                try:
                    frame = pending if pending is not None else self.reader.read(self.transport.sock)
                except (OSError, ValueError):
                    break
                except proto.ProtocolError as exc:
                    sys.stderr.write("fakephone: path %s: %s\n" % (self.path_id, exc))
                    break
                pending = None
                if frame is None:
                    break
                events = self.session.hub.receive(self.path_id, frame)
                retry = False
                for event in events:
                    kind = event[0]
                    if kind == "deliver":
                        self.session._inbound.put(event)
                    elif kind == "down":
                        self.session._inbound.put(("down", self.path_id))
                        return
                    elif kind == "peer_switch":
                        self.session._inbound.put(event)
                    elif kind == "ack_above":
                        self.session._inbound.put(("ack_above",))
                    elif kind == "pong":
                        self.session.phone.events.path(
                            "pong", event[1], current=self.session.hub.current_path)
                    elif kind == "backpressure":
                        # The reorder window is full: stop reading this path
                        # instead of dropping the frame (PATH-10).
                        pending = frame
                        retry = True
                        break
                if retry:
                    self.session.hub.await_reorder_space()
        except Exception as exc:
            dbg("path reader ended: %s: %s" % (type(exc).__name__, exc))
        finally:
            if not self._done and not self.session._ending:
                self.session._inbound.put(("down", self.path_id))


# --- the fake encoder's own state machine ---------------------------------
class EncoderState(enum.Enum):
    """What the ffmpeg process behind one window stream is doing.

    A stall is a state, not a pause flag: while STALLED the stream ignores
    every request to start it (a keyframe, a resize, a resume, a cleared
    backlog, a path switch), because a real stalled encoder does not come back
    because it was asked. Only --stall-for or closing the window leaves it.
    """
    IDLE = "idle"        # the window exists; no encoder yet
    HELD = "held"        # --first-frame-delay: the opening cover holds frame one
    RUNNING = "running"
    PAUSED = "paused"
    STALLED = "stalled"
    STOPPED = "stopped"


class EncoderEvent(enum.Enum):
    START = "start"              # open, resize, resume, keyframe, rotate, adopt, black
    HOLD = "hold"                # --first-frame-delay: hold frame one
    HOLD_ENDED = "hold-ended"    # the first-frame timer fired
    PAUSE = "pause"              # window.pause, or the phone's screen going off
    STALL = "stall"              # --stall-after
    STALL_ENDED = "stall-ended"  # --stall-for
    STOP = "stop"                # window.closed


class EncoderAction(enum.Enum):
    SPAWN = "spawn"                      # start ffmpeg, reset config/au counters
    KILL = "kill"                        # stop ffmpeg and join its reader
    CANCEL_TIMERS = "cancel-timers"      # stall-after and stall-for timers
    ANNOUNCE_STALL = "announce-stall"    # the ev stall line + the timers after it
    ANNOUNCE_RESUME = "announce-resume"  # the ev resume line
    IGNORE = "ignore"                    # one stderr line naming the request


def encoder_transition(state, event, resume=True):
    """(state, event) -> (state, actions). Pure; the caller runs the actions.

    `resume` is only read by START: the backlog-cleared caller passes
    `start(False)` so it cannot undo a pause that landed under it. Every other
    caller starts or restarts the encoder.
    """
    spawn = [EncoderAction.SPAWN]
    stop = [EncoderAction.CANCEL_TIMERS, EncoderAction.KILL]
    if state is EncoderState.IDLE:
        if event is EncoderEvent.START:
            return (EncoderState.RUNNING, spawn)
        if event is EncoderEvent.HOLD:
            return (EncoderState.HELD, [])
        if event is EncoderEvent.PAUSE:
            return (EncoderState.PAUSED, [])
        if event is EncoderEvent.STALL:
            return (EncoderState.STALLED, [EncoderAction.ANNOUNCE_STALL])
        if event is EncoderEvent.STOP:
            return (EncoderState.STOPPED, [EncoderAction.CANCEL_TIMERS])
        if event is EncoderEvent.HOLD_ENDED or event is EncoderEvent.STALL_ENDED:
            return (state, [EncoderAction.IGNORE])
    if state is EncoderState.HELD:
        if event is EncoderEvent.HOLD_ENDED:
            return (EncoderState.RUNNING, spawn)
        if event is EncoderEvent.START or event is EncoderEvent.HOLD:
            return (state, [EncoderAction.IGNORE])
        if event is EncoderEvent.PAUSE:
            return (EncoderState.PAUSED, [])
        if event is EncoderEvent.STALL:
            return (EncoderState.STALLED, [EncoderAction.ANNOUNCE_STALL])
        if event is EncoderEvent.STOP:
            return (EncoderState.STOPPED, [EncoderAction.CANCEL_TIMERS])
        if event is EncoderEvent.STALL_ENDED:
            return (state, [EncoderAction.IGNORE])
    if state is EncoderState.RUNNING:
        if event is EncoderEvent.START:
            return (state, [EncoderAction.KILL] + spawn)
        if event is EncoderEvent.PAUSE:
            return (EncoderState.PAUSED, [EncoderAction.KILL])
        if event is EncoderEvent.STALL:
            return (EncoderState.STALLED,
                    [EncoderAction.KILL, EncoderAction.ANNOUNCE_STALL])
        if event is EncoderEvent.STOP:
            return (EncoderState.STOPPED, stop)
        if (event is EncoderEvent.HOLD or event is EncoderEvent.HOLD_ENDED
                or event is EncoderEvent.STALL_ENDED):
            return (state, [EncoderAction.IGNORE])
    if state is EncoderState.PAUSED:
        if event is EncoderEvent.START:
            if resume:
                return (EncoderState.RUNNING, spawn)
            return (state, [EncoderAction.IGNORE])
        if event is EncoderEvent.STALL:
            return (EncoderState.STALLED, [EncoderAction.ANNOUNCE_STALL])
        if event is EncoderEvent.STOP:
            return (EncoderState.STOPPED, [EncoderAction.CANCEL_TIMERS])
        if (event is EncoderEvent.HOLD or event is EncoderEvent.HOLD_ENDED
                or event is EncoderEvent.PAUSE or event is EncoderEvent.STALL_ENDED):
            return (state, [EncoderAction.IGNORE])
    if state is EncoderState.STALLED:
        if event is EncoderEvent.STALL_ENDED:
            return (EncoderState.RUNNING,
                    [EncoderAction.CANCEL_TIMERS] + spawn
                    + [EncoderAction.ANNOUNCE_RESUME])
        if event is EncoderEvent.STOP:
            return (EncoderState.STOPPED, stop)
        if (event is EncoderEvent.START or event is EncoderEvent.HOLD
                or event is EncoderEvent.HOLD_ENDED or event is EncoderEvent.PAUSE
                or event is EncoderEvent.STALL):
            return (state, [EncoderAction.IGNORE])
    if state is EncoderState.STOPPED:
        if event is EncoderEvent.START or event is EncoderEvent.HOLD:
            return (state, [EncoderAction.IGNORE])
        if (event is EncoderEvent.PAUSE or event is EncoderEvent.STALL
                or event is EncoderEvent.HOLD_ENDED or event is EncoderEvent.STALL_ENDED
                or event is EncoderEvent.STOP):
            return (state, [])
    raise AssertionError("encoder: unhandled %r in %r" % (event, state))


# --- one encoder-backed window stream -------------------------------------
class WindowStream(object):
    def __init__(self, phone, stream_id, w, h, dpi, mode, pkg=None, activity=None, session=None):
        self.phone = phone
        # The Mac whose window this is: its frames go to that Mac alone (WIN-95).
        self.session = session
        self.stream_id = stream_id
        # `--codec hevc` is the bench arm; the Mac's hello decides whether it
        # may run, exactly as the real phone's choice does.
        self.codec = phone.stream_codec(session)
        # An app stream is snapped to the encoder's own alignment (ISS-39): the
        # Mac asks for the window's exact pixels and the phone keeps all of
        # them. The mirror keeps its screen-aspect rule.
        self.align = phone.encoder_align if mode == "app" else 16
        self.w = align_down(w, self.align)
        self.h = align_down(h, self.align)
        self.dpi = dpi
        self.mode = mode
        self.pkg = pkg
        self.activity = activity
        if mode == "phone":
            # A mirror of the phone's own screen: display 0, at the screen's aspect.
            self.w, self.h = mirror_fit(*turn_box(w, h, *phone.screen) + phone.screen)
            self.display_id = 0
        else:
            self.display_id = phone.next_display_id()
        self.label = "Home" if mode == "phone" else (self._label_for(pkg) or pkg)
        # The task's own label (`window.title`'s `title`): the app's name until
        # --label-after-window renames it (WIN-28).
        self.task_title = self.label
        self.task_id = phone.next_task_id()
        self._enc = None
        self._reader = None
        self._configured = False
        self._csd = None
        self._sent = None
        # A resume re-sends the last config (PROTOCOL `window.resume`: CONFIG +
        # keyframe), even though the encoder's parameter sets are unchanged.
        self._force_config = False
        self._config_thread = None
        self._config_stop = threading.Event()
        self._resize_timer = None
        self._au_index = 0
        # Cumulative across encoder restarts (pause/resume, keyframes), so the
        # e2e can tell that frames flowed again after a resume.
        self._frames_sent = 0
        # `stream.stats` window counters (reset on each 2 s send).
        self._stats_frames = 0
        self._stats_bytes = 0
        self._stats_kf = 0
        self._stats_kf_req = 0
        self._first_frame_at = None
        self._gap_done = False
        # The encoder is one explicit state (encoder_transition); --first-frame-
        # delay holds the first start, and a wake or resize before its timer
        # must not send the frame early.
        self._state = EncoderState.IDLE
        # --secure-after: the encoder sends solid black while a secure surface
        # would be blanked in the mirror.
        self._black = False
        self._stall_timer = None
        self._stall_end_timer = None
        self._power_timer = None
        # The `still` mode word: the picture stopped changing while the stream
        # stayed live, so the phone sends `window.still` instead of frames
        # (PHONE-21) and a key request reaches no input frame to encode.
        self._still = False
        self._lock = threading.Lock()

    @property
    def sender(self):
        return self.session.sender if self.session is not None else self.phone.sender

    @property
    def streaming(self):
        """True while the encoder is sending frames (stream.stats reads this)."""
        return self._state is EncoderState.RUNNING

    @staticmethod
    def _label_for(pkg):
        for app in APPS:
            if app["pkg"] == pkg:
                return app["label"]
        return None

    def title_message(self):
        """`window.title` as the real phone sends it: the app the display shows
        (`label`, `pkg`) and, on an app stream, its task's label (`title`,
        WIN-28). The fields stay apart; the Mac keeps a link's subject on the
        app, not the page."""
        msg = {"t": "window.title", "stream": self.stream_id,
               "label": self.label, "pkg": self.pkg or ""}
        if self.mode == "app":
            msg["title"] = self.task_title or self.label
            # WIN-84 (#443): a browser is on the task's top, its own or a
            # Custom Tab on this app's task (`--custom-tab`).
            msg["browser"] = self.phone.custom_tab() or self.pkg in self.phone.browser_pkgs()
        return msg

    def _picture(self):
        """window.content for the current size: where the picture sits in the frame
        (x, y, w, h). --pad gives a mirror a 2% black band at the right and bottom,
        the way a real encoder's frame does when its size and the screen's aspect
        differ. Read at each encoder start: a rotation changes the size."""
        if self.mode == "phone" and self.phone.args.pad:
            return (0, 0, (self.w - self.w // 50) & ~1, (self.h - self.h // 50) & ~1)
        return (0, 0, self.w, self.h)

    def _source(self):
        if self._black:
            return "color=c=black:size=%dx%d:rate=%d" % (self.w, self.h, FRAME_RATE)
        if self.mode == "phone":
            _, _, cw, ch = self._picture()
            source = "smptehdbars=size=%dx%d:rate=%d" % (cw, ch, FRAME_RATE)
            return source if (cw, ch) == (self.w, self.h) else source + ",pad=%d:%d:0:0:black" % (self.w, self.h)
        return "testsrc2=size=%dx%d:rate=%d" % (self.w, self.h, FRAME_RATE)

    def _cmd(self):
        # -re paces the source to real time; without it ffmpeg encodes as fast
        # as the CPU allows (thousands of fps for cheap patterns).
        crisp = self.phone.args.crisp_pattern and self.mode == "app" and not self._black
        image = getattr(self.phone.args, "image_frame", None) if not self._black else None
        if image:
            # A fixture picture is the whole stream, cover-cropped to the
            # stream's shape: no label or word sits on top of it.
            cmd = [FFMPEG, "-hide_banner", "-loglevel", "error", "-re",
                   "-loop", "1", "-framerate", str(FRAME_RATE),
                   "-i", image,
                   "-vf", "scale=%d:%d:force_original_aspect_ratio=increase,crop=%d:%d"
                          % (self.w, self.h, self.w, self.h)]
        elif crisp:
            # The pattern is the whole picture: no label or word may sit on top
            # of it, or the lossless source would not be what was encoded.
            path = self.phone.crisp_assets(self.w, self.h)
            cmd = [FFMPEG, "-hide_banner", "-loglevel", "error", "-re",
                   "-loop", "1", "-framerate", str(FRAME_RATE), "-i", path]
        else:
            cmd = [FFMPEG, "-hide_banner", "-loglevel", "error", "-re",
                   "-f", "lavfi", "-i", self._source()]
        # Still overlays, in order: the stream id/size label and, with
        # --text-frame, a large word on a white band for Live Text's analyser.
        overlays = []
        if crisp or image:
            pass
        elif self.phone.label_dir and self.h >= 48:
            text = "stream=%d %dx%d" % (self.stream_id, self.w, self.h)
            path = os.path.join(self.phone.label_dir,
                                "stream-%d-%dx%d.png" % (self.stream_id, self.w, self.h))
            if not os.path.exists(path):
                with open(path, "wb") as fp:
                    fp.write(render_text_png(text, 8 + len(text) * 12, 18,
                                             (255, 255, 255), (16, 16, 16), scale=2))
            overlays.append((path, "8:8"))
        word = None if crisp or image else getattr(self.phone.args, "text_frame", None)
        if word:
            digest = hashlib.md5(word.encode("utf-8")).hexdigest()[:8]
            path = os.path.join(self.phone.label_dir or tempfile.gettempdir(),
                                "livetext-%s-%dx%d.png" % (digest, self.w, self.h))
            band = max(64, self.h // 3)
            if not os.path.exists(path):
                with open(path, "wb") as fp:
                    fp.write(render_text_png(word, self.w, band,
                                             (16, 16, 16), (255, 255, 255)))
            # The band is static for the whole stream: the word never moves,
            # so an analysis taken at any moment sees the same picture.
            overlays.append((path, "0:%d" % ((self.h - band) // 2)))
        for index, (path, position) in enumerate(overlays):
            cmd += ["-i", path]
        if overlays:
            chain = []
            source = "[0:v]"
            for index, (_, position) in enumerate(overlays, start=1):
                out = "[v]" if index == len(overlays) else "[v%d]" % index
                chain.append("%s[%d:v]overlay=%s%s" % (source, index, position, out))
                source = out
            cmd += ["-filter_complex", ";".join(chain), "-map", "[v]"]
        if self.codec == "hevc":
            # The same 10 s GOP and no B-frames as the H.264 path; the headers
            # repeat so every keyframe carries VPS/SPS/PPS in-band, and libx265
            # emits Annex-B with `-f hevc`.
            cmd += ["-c:v", "libx265", "-preset", "ultrafast", "-tune", "zerolatency",
                    "-bf", "0", "-g", str(FRAME_RATE * 10), "-pix_fmt", "yuv420p",
                    "-x265-params",
                    "keyint=%d:min-keyint=%d:scenecut=0:repeat-headers=1:log-level=error"
                    % (FRAME_RATE * 10, FRAME_RATE * 10),
                    "-an", "-f", "hevc", "-"]
        else:
            cmd += ["-c:v", "libx264", "-preset", "ultrafast", "-tune", "zerolatency",
                    "-bf", "0", "-g", str(FRAME_RATE * 10), "-profile:v", "high",
                    "-pix_fmt", "yuv420p", "-x264-params", "aud=1", "-an", "-f", "h264", "-"]
            if self.phone.args.video_sizes:
                # Keep the encoder under the padded pattern's sizes; the filler
                # NALs top each unit up to the requested wire load.
                cmd[-4:-4] = ["-b:v", "20M", "-maxrate", "20M", "-bufsize", "2M"]
        return cmd

    def _handle(self, event, cause, resume=True):
        """Run one encoder event through the transition table and its actions.

        Actions that spawn or kill ffmpeg run under the window lock; the ev
        lines and stderr write run after it, so their own locks never nest
        under this one.
        """
        announce = []
        ignored = False
        with self._lock:
            before = self._state
            state, actions = encoder_transition(before, event, resume=resume)
            self._state = state
            for action in actions:
                if action is EncoderAction.SPAWN:
                    self._spawn_locked()
                elif action is EncoderAction.KILL:
                    self._stop_locked()
                elif action is EncoderAction.CANCEL_TIMERS:
                    self._cancel_timers_locked()
                else:
                    announce.append(action)
            ignored = any(action is EncoderAction.IGNORE for action in actions)
        if before is not state:
            sys.stderr.write("fakephone: stream %d encoder %s --%s--> %s\n"
                             % (self.stream_id, before.value, event.value, state.value))
        if ignored:
            sys.stderr.write("fakephone: stream %d %s ignored (%s)\n"
                             % (self.stream_id, cause, state.value))
        for action in announce:
            if action is EncoderAction.ANNOUNCE_STALL:
                self._announce_stall()
            elif action is EncoderAction.ANNOUNCE_RESUME:
                self.phone.events.resume(self.stream_id, self._frames_sent)

    def _spawn_locked(self):
        self._stop_locked()
        self._configured = False
        self._au_index = 0
        self._enc = subprocess.Popen(self._cmd(), stdout=subprocess.PIPE,
                                     stderr=subprocess.DEVNULL, stdin=subprocess.DEVNULL,
                                     bufsize=0)
        proc = self._enc
        self._reader = threading.Thread(target=self._read_loop, args=(proc,), daemon=True)
        self._reader.start()

    def _cancel_timers_locked(self):
        self._still = False
        for name in ("_stall_timer", "_stall_end_timer"):
            timer = getattr(self, name)
            if timer is not None:
                timer.cancel()
                setattr(self, name, None)

    def start_after(self, delay, alive):
        """The opening cover's fake: hold the first config and frame for a
        while. A wake, resize or keyframe in the meantime is ignored by the
        HELD state; a window closed in the meantime never starts it."""
        self._handle(EncoderEvent.HOLD, "start_after")

        def go():
            if alive():
                self._handle(EncoderEvent.HOLD_ENDED, "start_after")

        timer = threading.Timer(delay, go)
        timer.daemon = True
        timer.start()

    def start(self, resume=True, cause="start"):
        """(Re)start the encoder: used by open, resize, resume and keyframe.

        `resume=False` is the backlog-cleared path: it must not undo a pause
        that landed between the caller's check and this call (the paths layer
        drains the queue often, and Live Text pauses the stream under it).
        While STALLED every cause is ignored: a stalled encoder does not come
        back because it was asked.
        """
        if cause == "resume" and resume:
            self._force_config = True
        self._handle(EncoderEvent.START, cause, resume=resume)

    def black_for(self, seconds, alive):
        """Solid black frames for a secure surface, then the normal picture.

        alive() says whether this window is still open; a closed window must not
        be restarted by the timer.
        """
        self._black = True
        self.start(cause="black")
        time.sleep(seconds)
        self._black = False
        if alive():
            self.start(cause="black")

    def pause(self):
        self._handle(EncoderEvent.PAUSE, "pause")

    def _stall(self):
        """--stall-after: stop the encoder but keep the session and its socket.

        --stall-for restarts it after that many seconds: the picture comes
        back and a check can see the window's stall state clear.
        """
        self._handle(EncoderEvent.STALL, "stall")

    def _announce_stall(self):
        self.phone.events.stall(self.stream_id, self._frames_sent)
        if self.phone.args.power_locked_after > 0 and self._power_timer is None:
            # The person's power press lands with the stall: the phone re-lights
            # its VD group and says so, and the Mac must hold the last frame.
            self._power_timer = threading.Timer(
                self.phone.args.power_locked_after, self._power_locked)
            self._power_timer.daemon = True
            self._power_timer.start()
        if self.phone.args.stall_for > 0:
            timer = threading.Timer(self.phone.args.stall_for, self._resume_after_stall)
            timer.daemon = True
            self._stall_end_timer = timer
            timer.start()

    def _power_locked(self):
        """--power-locked-after: the phone's own power press with streams up."""
        self.phone.events.power_locked(self.stream_id)
        self.sender.send_json({"t": "power.locked"})

    def _resume_after_stall(self):
        self._handle(EncoderEvent.STALL_ENDED, "stall-for")

    def _begin_still(self):
        """The `still` mode word: stop sending frames, keep the session, and say so.

        The real phone's IdleFrameWatchdog sends `window.still` once its encoder
        has produced no output buffer for a second, and again each second while
        the silence lasts. The stream is live the whole time: only the picture
        stopped changing.
        """
        if self._still:
            return
        self._still = True

        def run():
            # The phone waits for a second of silence before it says so, and
            # then repeats once a second: the Mac's watchdog counts a still as a
            # heartbeat, so the window stays live throughout (PHONE-21).
            time.sleep(1.0)
            while self._still and self._state in (EncoderState.RUNNING, EncoderState.PAUSED):
                self.phone.events.still(self.stream_id)
                self.sender.send_json({"t": "window.still", "stream": self.stream_id})
                time.sleep(1.0)

        threading.Thread(target=run, name="fake-still-%d" % self.stream_id,
                         daemon=True).start()

    def stop(self):
        self._config_stop.set()
        self._handle(EncoderEvent.STOP, "stop")

    def _stop_locked(self):
        proc = self._enc
        self._enc = None
        if proc is not None:
            try:
                proc.kill()
            except OSError:
                pass
            try:
                proc.wait(timeout=5)
            except Exception:
                pass
        reader = self._reader
        self._reader = None
        if reader is not None and reader.is_alive() and reader is not threading.current_thread():
            reader.join(timeout=5)

    def _config_loop(self):
        """--config-every: the phone's config on a resume. The encoder keeps
        running, so the frames that follow are deltas against the chain the
        Mac had before this config. Nothing restarts here."""
        while not self._config_stop.wait(self.phone.args.config_every):
            if self._enc is None or not self._configured or self._csd is None:
                continue
            codec = self.codec
            wire = proto.CODEC_HEVC if codec == "hevc" else proto.CODEC_H264
            # The real phone's onConfig sends the picture rect on the config's
            # same lane first; the Mac refuses a config without it.
            x, y, cw, ch = self._picture()
            self.sender.send_in_order(proto.pack_json(
                {"t": "window.content", "stream": self.stream_id, "x": x, "y": y, "w": cw, "h": ch},
                self.stream_id))
            self.sender.send_config(self.stream_id, wire, self.w, self.h, self._csd)
            self.phone.events.video_config(self.stream_id, self.w, self.h, codec)

    def _read_loop(self, proc):
        wire_codec = proto.CODEC_HEVC if self.codec == "hevc" else proto.CODEC_H264
        splitter = proto.AccessUnitSplitter(wire_codec)
        while True:
            if self._enc is not proc:
                return
            try:
                chunk = proc.stdout.read(65536)
            except (OSError, ValueError):
                return
            if not chunk:
                for au in splitter.flush():
                    if self._enc is proc:
                        self._emit(au)
                return
            for au in splitter.feed(chunk):
                if self._enc is not proc:
                    return
                self._emit(au)

    def _emit(self, access_unit):
        if mode_on(self.phone.args, "still"):
            self._begin_still()
            # A still screen submits no input frames: the phone has nothing to
            # send but `window.still` (PHONE-21).
            return
        if self._still:
            # The mode was turned off: the picture moves again.
            self._still = False
        nals = proto.split_nals(access_unit)
        if not nals:
            return
        codec = self.codec
        wire_codec = proto.CODEC_HEVC if codec == "hevc" else proto.CODEC_H264
        if not self._configured:
            sets = (proto.extract_hevc_parameter_sets(nals) if codec == "hevc"
                    else proto.extract_sps_pps(nals))
            if sets is None:
                return
            self._configured = True
            self._csd = sets
            # An encoder restarted for a keyframe (window.keyframe) emits the
            # same parameter sets, so the Mac needs no config: the IDR alone
            # restarts the decoder. A resize's new sets are sent as before.
            sent = self._sent
            force = self._force_config
            self._force_config = False
            same = (not force and sent is not None and sets == sent[0]
                    and self.w == sent[1] and self.h == sent[2] and codec == sent[3])
            self._sent = (sets, self.w, self.h, codec)
            if not same:
                # Same lane as the config, so the Mac has the picture rect when the config lands.
                x, y, cw, ch = self._picture()
                self.sender.send_in_order(proto.pack_json(
                    {"t": "window.content", "stream": self.stream_id, "x": x, "y": y, "w": cw, "h": ch},
                    self.stream_id))
                self.sender.send_config(self.stream_id, wire_codec, self.w, self.h, sets)
                self.phone.events.video_config(self.stream_id, self.w, self.h, codec)
            if self.phone.args.config_every > 0 and self._config_thread is None:
                self._config_thread = threading.Thread(
                    target=self._config_loop, name="fake-config-%d" % self.stream_id,
                    daemon=True)
                self._config_thread.start()
            if (self.phone.args.stall_after and self._stall_timer is None
                    and self._state is EncoderState.RUNNING):
                # The phone's picture freezes while the session stays up: the
                # stale-picture and frozen-mode checks start here.
                self._stall_timer = threading.Timer(
                    self.phone.args.stall_after, self._stall)
                self._stall_timer.daemon = True
                self._stall_timer.start()
        flags = proto.FRAME_FLAG_KEY if proto.is_idr(nals, wire_codec) else 0
        # --video-sizes: the audiogap pattern's wire load (300 KB keyframes,
        # 30–80 KB deltas). Filler NALs only; the picture is unchanged.
        sizes = self.phone.args.video_sizes
        if sizes:
            key_bytes, delta_min, delta_max = sizes
            target = key_bytes if flags & proto.FRAME_FLAG_KEY \
                else random.randint(delta_min, delta_max)
            access_unit = proto.pad_access_unit(access_unit, target)
        # --frame-gap-after/--frame-gap-ms: one forced gap in delivered frames,
        # the freeze the stats e2e counts (no encoder restart, no new config).
        if self._first_frame_at is None:
            self._first_frame_at = time.monotonic()
        if (not self._gap_done and self.phone.args.frame_gap_after > 0
                and time.monotonic() - self._first_frame_at >= self.phone.args.frame_gap_after):
            self._gap_done = True
            time.sleep(max(0, self.phone.args.frame_gap_ms) / 1000.0)
        # The same monotonic microsecond clock pong.now uses: the Mac's
        # capture->receive estimate is meaningful for this fake too.
        pts = self.phone.clock_us()
        self._au_index += 1
        self.sender.send_frame(self.stream_id, pts, flags, access_unit)
        self._frames_sent += 1
        self._stats_frames += 1
        self._stats_bytes += len(access_unit)
        if flags & proto.FRAME_FLAG_KEY:
            self._stats_kf += 1
        if self.phone.args.frame_events and self._frames_sent % FRAME_RATE == 0:
            self.phone.events.frames(self.stream_id, self._frames_sent)


# --- device-wide audio tone (440 Hz sine → AAC, 48 kHz stereo) ---------------
class AudioTone(object):
    """One 440 Hz sine encoded to AAC-ADTS by ffmpeg, split into raw frames.

    Started on `audio.start`, stopped on `audio.stop` or session teardown.
    The ASC for AAC-LC 48 kHz stereo is 0x1190. AAC-LC has 1024 samples per
    frame, so pts and the send clock advance 21.33 ms, not the nominal 20 ms:
    sending 50 frames/s would put 6.7 % more audio on the wire than real time
    and the Mac's jitter buffer would grow until it dropped packets.
    """

    SAMPLE_RATE = 48000
    CHANNELS = 2
    FRAME_MS = 20
    FRAME_SAMPLES = 1024
    FRAME_US = FRAME_SAMPLES * 1_000_000 // SAMPLE_RATE
    CODEC = 3  # AAC-LC
    ASC = b"\x11\x90"

    def __init__(self, phone, session=None):
        self.phone = phone
        self.session = session
        self._thread = None
        self._stop = threading.Event()
        self._proc = None

    @property
    def sender(self):
        return self.session.sender if self.session is not None else self.phone.sender

    @property
    def running(self):
        return self._thread is not None and self._thread.is_alive()

    def start(self):
        if self.running:
            return
        self._stop.clear()
        self._thread = threading.Thread(target=self._run, daemon=True)
        self._thread.start()

    def stop(self):
        self._stop.set()
        proc = self._proc
        if proc is not None:
            try:
                proc.kill()
            except OSError:
                pass
        thread = self._thread
        if thread is not None and thread is not threading.current_thread():
            thread.join(timeout=3.0)
        self._thread = None

    def _run(self):
        cmd = [FFMPEG, "-hide_banner", "-loglevel", "error",
               "-f", "lavfi", "-i",
               "sine=frequency=440:sample_rate=%d" % self.SAMPLE_RATE,
               "-c:a", "aac", "-b:a", "64k", "-ac", str(self.CHANNELS),
               "-ar", str(self.SAMPLE_RATE), "-f", "adts", "-"]
        try:
            self._proc = subprocess.Popen(cmd, stdout=subprocess.PIPE,
                                          stderr=subprocess.DEVNULL,
                                          stdin=subprocess.DEVNULL, bufsize=0)
        except OSError as exc:
            sys.stderr.write("fakephone: audio ffmpeg failed: %s\n" % exc)
            return
        sender = self.sender
        if sender is None:
            return
        sender.send_audio_config(self.CODEC, self.SAMPLE_RATE, self.CHANNELS,
                                 self.FRAME_MS, self.ASC)
        self.phone.events.audio_config(self.CODEC, self.SAMPLE_RATE, self.CHANNELS)
        buf = bytearray()
        pts = 0
        proc = self._proc
        # Pace against an absolute deadline, not a sleep per frame: a 20 ms
        # Event.wait under load overshoots, and the error would accumulate into
        # seconds of lateness that the Mac rightly counts as jitter. If the
        # sender falls behind, the next frames go immediately until the clock
        # is caught up (the pipe buffers the encoder's own real-time output).
        started = None
        sent = 0
        while not self._stop.is_set():
            if self.sender is not sender:
                break
            try:
                chunk = proc.stdout.read(4096)
            except (OSError, ValueError):
                break
            if not chunk:
                break
            buf += chunk
            for frame in self._split_adts(buf):
                if self._stop.is_set() or self.sender is not sender:
                    break
                if started is None:
                    started = time.monotonic()
                due = started + sent * self.FRAME_US / 1_000_000.0
                delay = due - time.monotonic()
                if delay > 0:
                    self._stop.wait(delay)
                sender.send_audio_frame(pts, frame)
                pts += self.FRAME_US
                sent += 1
            del buf[:self._consumed]
        try:
            proc.kill()
        except OSError:
            pass

    _consumed = 0

    def _split_adts(self, buf):
        """Yield raw AAC frames from ADTS bytes; sets self._consumed."""
        out = []
        pos = 0
        n = len(buf)
        while pos + 7 <= n:
            if buf[pos] != 0xFF or (buf[pos + 1] & 0xF0) != 0xF0:
                pos += 1
                continue
            length = ((buf[pos + 3] & 0x03) << 11) | (buf[pos + 4] << 3) | ((buf[pos + 5] & 0xE0) >> 5)
            if length < 7 or pos + length > n:
                break
            out.append(bytes(buf[pos + 7:pos + length]))
            pos += length
        self._consumed = pos
        return out


# --- session ---------------------------------------------------------------
class Session(object):
    def __init__(self, phone, conn, addr, on_end):
        self.phone = phone
        self.sock = conn
        self.addr = addr
        self._on_end = on_end
        # One ui.settle per display at a time (PROTOCOL.md "UI tree" item 6,
        # MCP-115): the displays whose settle has not answered yet. Settles on
        # other displays run beside it, and ui.tree, ui.press and ui.type
        # (answered at once here) never wait on one.
        self._ui_settling = set()
        self._ui_settling_lock = threading.Lock()
        # ui.tree reads this session made (--tree-variant's second read differs).
        self._tree_reads = 0
        # The latest ui.tree reply's rows by `k`, for ui.press (item 8).
        self._tree_latest = {}
        # How many of the fake list's rows are scrolled above its top (MCP-118).
        self._list_top = 0
        # What each window's search field holds, by stream (`ui.type`).
        self._typed = {}
        self.sender = None
        self.client_id = None
        self.client_name = None
        # The hello's R4 capability, read before the Sender exists.
        self.mac_video_chunks = False
        self.mac_fp_hex = None          # the Mac's point fingerprint (hello `fp`)
        # The Mac's clipboard switch (`clip.enable`): the phone starts with sync
        # off, so a scripted copy sends nothing until the Mac says otherwise
        # (docs/PROTOCOL.md "Clipboard sync").
        self.clip_gate = None
        # --dnd-person-after arms once per session (see _arm_person_dnd).
        self._person_dnd_armed = False
        self.windows = {}
        # WIN-44: the task id a `window.task` named, and the stream it came
        # from, so an adopt can answer and a move-to-phone can close it.
        self._report_source = None
        self._unknown_types = set()
        self.audio = AudioTone(phone, self)
        self._fs_jobs = {}              # id -> {"cancel": Event, "thread": Thread}
        self._fs_write = None           # the one fs.write in flight
        self._fs_lock = threading.Lock()
        # fs.thumb: at most three accepted ids, one generator at a time. The
        # one worker is enforced by _thumb_lock, which the check reads back
        # through the events' `active` field.
        self._fs_thumbs = {}            # id -> {"cancel": Event, "held": bool, "thread": Thread}
        # `stream.stats`: session-wide switch and the next 2 s deadline.
        self.stats_on = False
        self._stats_next = 0.0
        self._stats_drop_sent = False
        self._stats_sent = 0
        self._thumb_lock = threading.Lock()
        self._thumb_held_once = False
        # The folders the Mac has open (docs/PROTOCOL.md "Watching"); nothing
        # is watched before fs.watch and everything stops with the session.
        self._watcher = FsWatchFake(phone.fs) if phone.fs is not None else None
        if self._watcher is not None:
            self._watcher.on_changes(self._on_fs_changes)
        # Fake Live Updates (docs/design/notify.md): one ticker per session and
        # the same one-per-second coalescing the real phone applies.
        self._live_thread = None
        self._live_stop = threading.Event()
        self._live_lock = threading.Lock()
        self._live_last = {}
        self._live_pending = {}
        # --notify-rejoin: the fake's active set, moved while the wire is down
        # (ISS-5). Per session, so a fresh session starts from the first enable.
        self._notify_rejoin = None
        self._live_flusher = None
        # Paths (docs/PROTOCOL.md "Paths"): the hello is read by FakePhone's
        # connection handler, which needs it to choose the slot.
        self.hello = None
        self.session_id = None
        self.path_id = None
        self.hub = None
        self._inbound = queue.Queue()
        self._path_conns = {}
        self._attach_lock = threading.Lock()
        self._ending = False
        self._teardown_done = False
        self._ended = threading.Event()
        self._welcomed = False
        self._grace_deadline = None
        self._ticker = None
        self._thread = threading.Thread(target=self._run, daemon=True)
    def start(self):
        self._thread.start()

    def close(self):
        # The path readers own the sockets after the handshake, so closing the
        # founding socket no longer makes the session's own loop return. Wake
        # it here: shutdown() joins this thread and its teardown writes the
        # `closed` event the e2e's disconnected phase waits for.
        self._ending = True
        self._inbound.put(("stop",))
        for sock in (getattr(self, "sock", None),):
            if sock is None:
                continue
            try:
                sock.shutdown(socket.SHUT_RDWR)
            except OSError:
                pass
            try:
                sock.close()
            except OSError:
                pass

    def _run(self):
        """Handshake, then the session's one dispatch loop.

        The TLS wrap and the hello are done by FakePhone's connection handler
        (it needs the hello to choose the session slot); this thread owns the
        pairing state, the paths and every feature message after it.
        """
        try:
            if not self.authenticate(self.hello):
                return
            self._begin_paths()
            self._main_loop()
        except proto.ProtocolError as exc:
            sys.stderr.write("fakephone: session error: %s\n" % exc)
        except Exception as exc:
            dbg("session dropped: %s: %s" % (type(exc).__name__, exc))
        finally:
            self._teardown()

    def _teardown(self):
        if self._teardown_done:
            return
        self._teardown_done = True
        self._ending = True
        self._live_stop.set()
        try:
            self.audio.stop()
        except Exception:
            pass
        self._cancel_fs_reads()
        if self._watcher is not None:
            self._watcher.close()
        for stream_id in list(self.windows):
            self.windows[stream_id].stop()
        self.windows.clear()
        for conn in list(self._path_conns.values()):
            conn.stop()
        self._path_conns.clear()
        if self.hub is not None:
            self.hub.close_all()
        if self.sender:
            self.sender.close()
        if self.phone.sender is self.sender:
            self.phone.sender = None
        try:
            self.sock.close()
        except OSError:
            pass
        self.phone.events.session("closed")
        self._on_end(self)
        self._ended.set()

    # -- paths --
    def _begin_paths(self):
        """The session is founded: the founding socket becomes path one."""
        self.hub = paths.PathHub(log=dbg, on_seq=self._log_seq)
        self.sock.settimeout(None)
        transport = paths.Transport(self.path_id, self.sock,
                                    getattr(self.sock, "raw_socket", lambda: self.sock)())
        self.hub.start(transport)
        self._path_conns[self.path_id] = PathConn(self, self.path_id, transport)
        self._path_conns[self.path_id].start()
        self.sender = Sender(self.hub.send, lambda stream: self.phone.on_backlog_cleared(self, stream),
                             events=self.phone.events)
        self.sender.video_chunks = self.mac_video_chunks
        self.phone.sender = self.sender
        self.phone.events.path("up", self.path_id, current=self.path_id, joined=False)
        self._apply_path_flags(self.path_id, 1)
        self._ping_on_welcome(self.path_id)
        # The tail the v2 welcome did itself, now that reliable frames have a
        # path layer to travel through.
        self.send_state()
        if self.phone.args.clip_on_welcome is not None:
            text = self.phone.args.clip_on_welcome
            self._send({"t": "clip.set", "text": text})
            self.phone.events.clip("tx", text)
        if self.phone.args.share:
            threading.Thread(target=self._send_shares, daemon=True).start()
        if self.phone.args.clip_copy is not None:
            threading.Thread(target=self._send_clip_copy, daemon=True).start()
        self._arm_drop()
        self._ticker = threading.Thread(target=self._tick_loop, daemon=True)
        self._ticker.start()

    def attach_conn(self, conn, msg):
        """A join (PATH-3): attach the socket and answer welcome.session.

        Called on the joining connection's own thread after the hello; returns
        "attached", "too_many" or "busy"."""
        with self._attach_lock:
            if self.hub is None or not self._welcomed or self._ending:
                return "busy"
            path_id = msg.get("path")
            if not isinstance(path_id, str) or not path_id:
                path_id = paths_random_id(self._path_conns)
            if path_id in self._path_conns or self.hub.path_count >= paths.MAX_PATHS:
                return "too_many"
            conn.settimeout(None)
            transport = paths.Transport(path_id, conn,
                                        getattr(conn, "raw_socket", lambda: conn)())
            if not self.hub.attach(transport, joined=True):
                return "too_many"
            # Attach before the welcome: a debug.paths reply racing the join
            # must not miss the path the Mac is about to hear about.
            self._path_conns[path_id] = PathConn(self, path_id, transport)
            # --ping-on-welcome: the phone's ticker runs on its session thread
            # while the join is attached here, on the acceptor: its ping can be
            # on the wire ahead of the join's welcome. Model that race.
            self._ping_on_welcome(path_id)
            self.hub.send_json_on(path_id, {"t": "welcome", "session": self.session_id,
                                            "device": self.device_message()})
            self._path_conns[path_id].start()
            # D-1: a joined path is pinged at once, also when it is the only one.
            self.hub.ping_now(path_id)
            self.phone.events.path("up", path_id, current=self.hub.current_path, joined=True)
            self._apply_path_flags(path_id, len(self._path_conns))
            dbg("paths: joined %s" % path_id)
            return "attached"

    def _ping_on_welcome(self, path_id):
        """--ping-on-welcome: the phone's first ping names the path it has just
        attached. D-1: only a join is pinged at once; a founder is not, because
        a session with one path is never pinged."""
        if not self.phone.args.ping_on_welcome:
            return
        if self.hub.path_count < 2:
            return
        self.hub.ping_now(path_id)

    def _log_seq(self, path_id, seq):
        self.phone.events.rel(path_id, seq)

    @staticmethod
    def _path_selector_matches(selector, path_id, index):
        return selector == "all" or selector == path_id or selector == str(index)

    def _apply_path_flags(self, path_id, index):
        """--no-pong/--slow-pong/--drop-path: startup flags name a path by its
        id or its join order; a check that does not know the Mac's random id
        uses the order."""
        for selector in self.phone.args.no_pong:
            if self._path_selector_matches(selector, path_id, index):
                self.hub.set_pong_mode(path_id, True)
        for selector, ms in self.phone.args.slow_pong:
            if self._path_selector_matches(selector, path_id, index):
                try:
                    delay = float(ms)
                except ValueError:
                    delay = 0.0
                self.hub.set_pong_mode(path_id, delay)
        for selector, word, seconds in self.phone.args.drop_path:
            if word != "after":
                raise SystemExit("fakephone: --drop-path takes PATH after SECONDS")
            if not self._path_selector_matches(selector, path_id, index):
                continue
            if selector == "all" and index != 1:
                # One timer for "all": paths that join later are collected when
                # it fires, not given a fresh delay each.
                continue
            try:
                delay = float(seconds)
            except ValueError:
                raise SystemExit("fakephone: --drop-path SECONDS is not a number")
            threading.Timer(delay, self._drop_path_later, args=(selector,)).start()

    def _drop_path_later(self, selector):
        for index, path_id in enumerate(list(self._path_conns), start=1):
            if self._path_selector_matches(selector, path_id, index):
                self._inbound.put(("drop", path_id))

    def _tick_loop(self):
        while not self._ending:
            time.sleep(0.25)
            if self._ending:
                return
            self._inbound.put(("tick",))

    def _path_down(self, path_id):
        conn = self._path_conns.pop(path_id, None)
        self.hub.detach(path_id)
        if conn is not None:
            conn.stop()
        self.phone.events.path("down", path_id, current=self.hub.current_path)
        if self.hub.path_count == 0:
            if self._grace_deadline is None:
                self._grace_deadline = time.monotonic() + 30.0
                sys.stderr.write("fakephone: paths: no path, 30 s grace\n")
            self.phone.events.path("grace", path_id, current=None)
        self._pump_ended()

    def _tick_paths(self):
        if self.hub is None or self._ending:
            return
        self._tick_stats()
        self.hub.ping_all(active=self.phone.screen_state == "on")
        for lost in self.hub.pong_timeouts():
            self.phone.events.path("pong_lost", lost, current=self.hub.current_path)
        for stale in self.hub.joined_timeouts():
            dbg("path joined without a pong: dropped")
            self._path_down(stale)
        if self.hub.path_count == 0:
            if self._grace_deadline is None:
                self._grace_deadline = time.monotonic() + 30.0
                sys.stderr.write("fakephone: paths: no path, 30 s grace\n")
                self.phone.events.path("grace", None, current=None)
            elif time.monotonic() >= self._grace_deadline:
                sys.stderr.write("fakephone: paths: grace expired\n")
                self._end_session()
        else:
            self._grace_deadline = None

    def _follow_switch(self, target, seq, arrived_on):
        planned_from = arrived_on if (arrived_on != target and self.hub.has_path(arrived_on)) else None
        if planned_from is not None:
            # The marker arrived on the path being left: our own marker is the
            # last frame we send on it, so the Mac has read everything before
            # it and closes that path after its drain. It stays attached as a
            # standby until then, and is never closed by this side (E-3).
            self.hub.send_marker_on(planned_from, target)
            self.hub.move_to(target)
        else:
            self.hub.move_to(target)
            self.hub.send_marker(target)
        self.hub.replay_on_current()
        self.phone.events.path("switch", target, current=self.hub.current_path,
                               arrived_on=arrived_on, seq=seq)
        self._pump_ended()

    def _pump_ended(self):
        return

    def _end_session(self):
        self._ending = True
        self._inbound.put(("stop",))

    def _main_loop(self):
        while not self._ending:
            try:
                item = self._inbound.get(timeout=0.25)
            except queue.Empty:
                continue
            kind = item[0]
            if kind == "deliver":
                self._dispatch_frame(item[1])
            elif kind == "down":
                self._path_down(item[1])
            elif kind == "peer_switch":
                self._follow_switch(item[1], item[2], item[3])
            elif kind == "drop":
                self._path_down(item[1])
            elif kind == "tick":
                self._tick_paths()
            elif kind == "call":
                item[1]()
            elif kind == "ack_above":
                sys.stderr.write("fakephone: paths: ack above what was sent\n")
                self._end_session()
            elif kind == "stop":
                break

    def _dispatch_frame(self, frame):
        if frame.type == proto.TYPE_JSON:
            msg = proto.unpack_json(frame)
            self.phone.events.rx(msg)
            if msg.get("t") in WRITE_TYPES:
                self.phone.events.write(msg.get("t"))
            # Back/Home/Recents and typed text reach the phone as one
            # message, not as key frames: they are input events too.
            if msg.get("t") in INPUT_TYPES:
                self.phone.events.input(msg.get("t"))
            self._handle_json(msg)
        elif frame.type == proto.TYPE_TOUCH:
            action, pointer, nx, ny = proto.unpack_touch(frame)
            self.phone.events.input("touch")
            self.phone.events.touch(frame.stream, action, pointer, nx, ny)
        elif frame.type == proto.TYPE_SCROLL:
            nx, ny, h, v = proto.unpack_scroll(frame)
            self.phone.events.input("scroll")
            self.phone.events.scroll(frame.stream, nx, ny, h, v)
        elif frame.type == proto.TYPE_KEY:
            action, keycode, meta = proto.unpack_key(frame)
            self.phone.events.input("key")
            self.phone.events.key(frame.stream, action, keycode, meta)
        elif frame.type == proto.TYPE_HOVER:
            action, nx, ny = proto.unpack_hover(frame)
            self.phone.events.input("hover")
            self.phone.events.hover(frame.stream, action, nx, ny)
        elif frame.type == proto.TYPE_APK_DATA:
            self._on_apk_data(frame.stream, frame.payload)
        elif frame.type == proto.TYPE_DROP_DATA:
            self._on_drop_data(frame.stream, frame.payload)
        elif frame.type == proto.TYPE_CLIP_DATA:
            self._on_clip_data(frame.stream, frame.payload)
        elif frame.type == proto.TYPE_FS_DATA:
            self._on_fs_data(frame.stream, frame.payload)
        elif frame.type not in self._unknown_types:
            self._unknown_types.add(frame.type)
            sys.stderr.write("fakephone: ignoring unknown frame type 0x%02x\n" % frame.type)

    # -- handshake --
    def _send(self, obj):
        # Pairing sends get their own event line (the e2e `tls` matrix reads
        # the phone's side of the flow verbatim); feature traffic is rx-only,
        # so the older event counts stay unchanged.
        if str(obj.get("t", "")).startswith("pair."):
            self.phone.events.tx(obj)
        if self.sender is None:
            # Before the welcome there is no path layer: pairing frames are
            # bare, as the protocol says.
            self.sock.sendall(proto.pack_json(obj))
        else:
            self.sender.send_json(obj)

    def authenticate(self, msg):
        """The phone's side of the hello (parity with Session.kt): the Mac's
        fingerprint comes from the TLS handshake's client certificate, never
        from a hello field. A pinned Mac that still presents its stored
        fingerprint gets `welcome`; anything else pairs via §4."""
        self.client_id = msg.get("clientId")
        self.client_name = msg.get("name", "")
        self.mac_video_chunks = msg.get("videoChunks") is True
        if self.phone.refuse_connections:
            # The phone's master switch: every Mac, paired or not.
            return self._refuse("connections_off", "refused_connections")
        if self.phone.refuse_pairings and self.phone.store.pinned_for(self.client_id) is None:
            # The pairing switch: unknown Macs only, before any code exists. A
            # Mac that asked to pair is refused in words; one that believes it
            # is paired is closed without a reply (docs/specs/pairing.md PAIR-12).
            if msg.get("pair"):
                return self._refuse("pairing_off", "refused_pairing")
            return False
        if self.phone.args.legacy_phone:
            # A v1 phone answers hello with its challenge and then waits for
            # auth like any v1 phone would; the v2 Mac surfaces the version
            # mismatch and hangs up. Kill the read only when the Mac goes.
            self.mac_fp_hex = ""
            self.nonce = proto.gen_nonce_hex()
            self._send({"t": "challenge", "nonce": self.nonce, "id": self.phone.store.device_id})
            while True:
                frame = proto.recv_frame(self.sock)
                if frame is None:
                    return False
        # §1: the phone pins what the handshake presented; no self-report.
        self.mac_fp_hex = (proto.point_fp_from_der(self.sock.client_der)
                           if getattr(self.sock, "client_der", None) else "")
        pinned = self.phone.store.pinned_for(self.client_id)
        if pinned is not None:
            if not hmac.compare_digest(pinned, self.mac_fp_hex):
                self._send_error("bad_pin", "this Mac's certificate changed; pair again")
                # The Mac must read the error before the close lands: hold the
                # with the same write-then-close shape Session.kt uses.
                while True:
                    try:
                        if proto.recv_frame(self.sock) is None:
                            break
                    except (proto.ProtocolError, OSError):
                        break
                return False
            self.phone.events.session("auth_ok")
            return self.greet()
        if not msg.get("pair"):
            # A Mac that holds our pin but which this phone forgot: the phone
            # says so at once (PAIR-23) instead of leaving it in the pairing
            # phase until its own handshake timeout.
            return self._refuse("not_paired", "refused_not_paired",
                                "this phone does not have a pairing with this Mac")
        return self.pair_request_flow()

    # -- v2 code pairing (§4): the Mac asks (pair.request), the phone commits --
    def pair_request_flow(self):
        """The Mac's pair.request is the pairing intent; the phone answers with
        pair.commit (fresh Np, phoneFP‖macFP bound) before the Mac releases its
        nonce, then reveals and shows the code with its Allow prompt."""
        frame = proto.recv_frame(self.sock)
        if frame is None:
            return False
        if frame.type != proto.TYPE_JSON:
            self._send_error("protocol", "expected pair.request")
            return False
        msg = proto.unpack_json(frame)
        self.phone.events.rx(msg)
        if msg.get("t") != "pair.request":
            self._send_error("protocol", "expected pair.request")
            return False
        if time.time() < self.phone.pair_cooldown_until:
            # A phone inside its post-deny window: Session.kt's onPairRequest
            # refuses with its own code, so the Mac's sheet says to wait
            # (PAIR-5). sendError always carries `stream: 0` for a
            # session-level error; the fake matches that wire shape.
            self._send_error("pair_cooldown", "pairing is cooling down after a denied prompt", 0)
            return False
        self.np = os.urandom(16)
        phone_fp = bytes.fromhex(self.phone.fp_hex)
        mac_fp = bytes.fromhex(self.mac_fp_hex)
        commit = hashlib.sha256(b"pd-commit-v2" + self.np + phone_fp + mac_fp).digest()
        self._send({"t": "pair.commit", "c": commit.hex()})
        frame = proto.recv_frame(self.sock)
        if frame is None:
            return False
        if frame.type != proto.TYPE_JSON:
            self._send_error("protocol", "expected pair.nonce")
            return False
        msg = proto.unpack_json(frame)
        self.phone.events.rx(msg)
        if msg.get("t") != "pair.nonce":
            self._send_error("pair_commit", "expected pair.nonce")
            return False
        try:
            nm = bytes.fromhex(msg.get("n") or "")
        except ValueError:
            nm = b""
        if len(nm) != 16:
            self._send_error("pair_commit", "bad nonce")
            return False
        dbg("reveal sent; decision next")
        self._send({"t": "pair.reveal", "n": self.np.hex()})
        # §4: the code derives from the REAL TLS exporter on both ends —
        # pyOpenSSL's export_keying_material is the same RFC 8446 §7.5 formula
        # ExporterV2 runs on the Mac, so the screens show the same code (the
        # e2e `pair` check asserts the equality; K4 asserts it on-device).
        exporter = self.exporter()
        if exporter is None:
            raise proto.ProtocolError("pair.reveal: no exporter from TLS")
        preimage = hashlib.sha256(b"pd-code-v2" + exporter +
                                  mac_fp + phone_fp + nm + self.np).digest()
        code = int.from_bytes(preimage[:8], "big") % 1000000
        code = "%06d" % code
        self.phone.report_code(code)
        answer = self.decision()
        if answer is not True:
            self.prompt_ended(answer)
            return False
        dbg("decision true; storing pin")
        self.phone.store.add_pinned_client(self.client_id, self.client_name, self.mac_fp_hex)
        dbg("pin stored; sending pair.ok")
        self._send({"t": "pair.ok", "phoneFP": self.phone.fp_hex, "macFP": self.mac_fp_hex})
        dbg("pair.ok sent")
        self.phone.events.session("paired")
        if not self.phone.take_place(self):
            # PAIR-45: the places filled while the prompt waited. The pin stays.
            return self._refuse("full", "refused_full", "already connected to %d Macs" % self.phone.args.max_macs,
                                max=self.phone.args.max_macs)
        return self.greet()

    def exporter(self):
        """The REAL RFC 8446 §7.5 exporter of this TLS session (32 bytes):
        pyOpenSSL's export is the formula both stacks agree on. Never logged;
        memory only."""
        material = getattr(self.sock, "exporter", None)
        if material is None:
            dbg("no exporter on %r (sock type %s)" % (self.sock, type(self.sock).__name__))
            return None
        try:
            data = material(b"EXPORTER-contigua-pair", 32)
        except Exception as exc:
            dbg("exporter unavailable: %s: %s" % (type(exc).__name__, exc))
            return None
        if not data or len(data) != 32:
            dbg("exporter came back %r" % data)
            return None
        return data

    def prompt_ended(self, answer):
        """The prompt's outcome on the wire: a Deny is `pair_denied` and opens
        the 30 s window (Session.kt ReaderWork.PairDenied); a Mac Cancel is
        silence, as the phone's `onPairingEnded` path is."""
        if answer is not False:
            return
        self.phone.pair_cooldown_until = time.time() + self.phone.cooldown_window
        self.phone.events.session("denied")
        self._send_error("pair_denied", "pairing denied", 0)

    def decision(self):
        """True = Allow, False = Deny, None = the Mac hung up first (Cancel)."""
        if self.phone.deny_remaining > 0:
            # --deny N replays the person dismissing the prompt N times; each
            # denial starts the real phone's cooldown window.
            self.phone.deny_remaining -= 1
            dbg("decision false (deny %d left)" % self.phone.deny_remaining)
            return False
        if not self.phone.args.auto_allow:
            result = self.phone.ask_allow(self.client_name)
            return result
        deadline = time.time() + self.phone.args.allow_delay
        while True:
            left = deadline - time.time()
            if left <= 0:
                return True
            # The TLS layer may hold decoded bytes: select the raw socket.
            readable = getattr(self.sock, "raw_socket", lambda: self.sock)()
            ready, _, _ = select.select([readable], [], [], left)
            if ready:
                # The Mac says nothing while a person decides: readable means it hung up.
                return None

    def device_message(self):
        message = {
            "id": self.phone.store.device_id,
            "name": self.phone.name,
            "model": DEVICE_MODEL,
            "sdk": 36,
            "screen": {"w": SCREEN_W, "h": SCREEN_H, "dpi": SCREEN_DPI},
            "locked": True,
        }
        # The encoder's own limits (`welcome.device.encoder`, ISS-39): absent on
        # a phone whose build predates the report, which keeps the Mac's 16 px
        # rule.
        if self.phone.args.encoder_report:
            message["encoder"] = {
                "widthAlign": self.phone.encoder_align,
                "heightAlign": self.phone.encoder_align,
                "maxWidth": self.phone.encoder_max_w,
                "maxHeight": self.phone.encoder_max_h,
                "maxPixels60": self.phone.encoder_pixels,
            }
        return message

    def greet(self):
        """`welcome`, or `setup` while --setup says the shell service is not
        there (PAIR-40): then this connection only tells the Mac what is
        missing, and closes once the service would listen."""
        if self.phone.setup_needs is None:
            self.welcome()
            return True
        reader = proto.FrameReader()
        said = None
        while True:
            needs = self.phone.setup_needs
            if needs is None:
                self.phone.events.session("setup_ended")
                return False
            if needs != said:
                said = needs
                device = {k: v for k, v in self.device_message().items() if k in ("id", "name", "model")}
                self._send({"t": "setup", "device": device, "needs": needs})
                self.phone.events.session("setup_" + needs)
            try:
                frame = reader.read(self.sock, 0.1)
            except socket.timeout:
                continue
            if frame is None:
                return False
            if frame.type == proto.TYPE_JSON:
                self.phone.events.rx(proto.unpack_json(frame))
            self._send_error("protocol", "this phone is still being set up", 0)
            return False

    def welcome(self):
        self._welcomed = True
        self.phone.session_welcomed(self)
        self.phone.events.welcome(self.session_id)
        self._send({"t": "welcome", "session": self.session_id,
                    "device": self.device_message()})
        # SET-DEV-27: the phone's page-read switch follows every welcome.
        self._send({"t": "page.state", "on": self.phone.page_reading})
        self.phone.events.page_state(self.phone.page_reading, "welcome")
        # SHARE-26: the page already open is the first one seen.
        self._push_page_seen(None)

    def _label_later(self):
        """--label-after-window: once that many windows of the app are open the
        phone renames their tasks, and each app stream carries its own new label
        (`window.title`'s `title`, WIN-28)."""
        time.sleep(1)
        pkg = self.phone.args.label_pkg
        labels = [t for t in self.phone.args.label_to.split(",") if t]
        sent = 0
        mine = [w for w in self.windows.values() if w.mode == "app" and w.pkg == pkg]
        for index, window in enumerate(sorted(mine, key=lambda w: w.stream_id)):
            text = labels[index] if index < len(labels) else labels[-1] if labels else None
            if text is None:
                continue
            window.task_title = text
            self._send(window.title_message())
            sent += 1
        sys.stderr.write("fakephone: label change for %d stream(s)\n" % sent)
        self.phone.events.window("title", 0)

    def _arm_drop(self):
        """--drop-after: this session drops like a Wi-Fi loss this long after the
        welcome, and the fake keeps serving, so the Mac reconnects to the same
        phone with the same memory (the one-shot flag is the phone's, not the
        session's: the second session must stay up)."""
        after = self.phone.args.drop_after
        if after <= 0 or self.phone.dropped_once:
            return
        self.phone.dropped_once = True
        threading.Thread(target=self._drop_later, args=(after,), daemon=True).start()

    def _drop_later(self, seconds):
        time.sleep(seconds)
        self.close()


    def send_state(self):
        """The `state` message, with `dnd` only when the phone supports it."""
        state = {"t": "state", "locked": self.phone.locked, "battery": self.phone.battery,
                 "charging": self.phone.charging,
                 "screen": self.phone.screen_state, "panel": self.phone.panel_state,
                 "lockSource": self.phone.lock_source}
        # The most app windows this phone allows at once (WIN-32). The Phone
        # Mirror is a separate encoder and is not counted.
        if self.phone.args.max_windows is not None:
            state["maxWindows"] = self.phone.args.max_windows
        others = self.phone.others_of(self)
        if others:
            state["others"] = others
        if self.phone.secure_state is not None:
            state["secure"] = self.phone.secure_state
        if self.phone.zen.supported:
            state["dnd"] = self.phone.zen.name()
        if self.phone.fake_ringer.supported:
            state["ringer"] = self.phone.fake_ringer.mode
        if self.phone.fake_volume.supported:
            state["volume"] = self.phone.fake_volume.level
            state["volumeMax"] = self.phone.fake_volume.maximum
        if self.phone.fake_hotspot.supported:
            state["hotspot"] = "on" if self.phone.fake_hotspot.on else "off"
            if self.phone.fake_hotspot.on:
                state["hotspotShare"] = self.phone.fake_hotspot.share
            state["hotspotShares"] = ["wifi", "mobile"]
        self._send(state)

    def _send_shares(self):
        """--share: what a person shares with "Send to Mac" (docs/design/sharein.md)."""
        time.sleep(self.phone.args.share_delay)
        for share_id, spec in enumerate(self.phone.args.share, start=1):
            kind, _, value = spec.partition(":")
            sender = self.sender
            if sender is None:
                return
            if kind == "text":
                sender.send_json({"t": "share.text", "text": value})
                self.phone.events.share("text", value)
            elif kind in ("image", "file"):
                with open(value, "rb") as handle:
                    data = handle.read()
                name = os.path.basename(value)
                if kind == "image":
                    mime = "image/png" if name.lower().endswith(".png") else "image/jpeg"
                else:
                    # SHARE-22: any type, as the phone resolves it; never a wildcard.
                    mime = mimetypes.guess_type(name, strict=False)[0] or "application/octet-stream"
                sender.send_in_order(proto.pack_json({"t": "share.file", "id": share_id, "name": name, "mime": mime}))
                for offset in range(0, len(data), 256 * 1024):
                    sender.send_in_order(proto.pack_frame(proto.TYPE_SHARE_DATA, share_id, data[offset:offset + 256 * 1024]))
                digest = hashlib.sha256(data).hexdigest()
                sender.send_in_order(proto.pack_json({"t": "share.end", "id": share_id, "size": len(data), "sha256": digest}))
                self.phone.events.share(kind, value, size=len(data), sha256=digest, mime=mime)
            time.sleep(0.5)

    def _handle_json(self, msg):
        kind = msg.get("t")
        handlers = {
            "ping": self._on_ping,
            "apps.list": self._on_apps_list,
            "apps.icon": self._on_apps_icon,
            "window.open": self._on_window_open,
            "window.adopt": self._on_window_adopt,
            "link.open": self._on_link_open,
            "link.navigate": self._on_link_navigate,
            "window.resize": self._on_window_resize,
            "window.close": self._on_window_close,
            "window.pause": self._on_window_pause,
            "window.resume": self._on_window_resume,
            "window.keyframe": self._on_window_keyframe,
            "stream.stats": self._on_stream_stats,
            "window.quality": self._on_window_quality,
            "window.launch": self._on_window_launch,
            "task.continue": self._on_task_continue,
            "task.front": self._on_task_front,
            "page.front": self._on_page_front,
            "page.enable": self._on_page_enable,
            "task.release": self._on_task_release,
            "ui.tree": self._on_ui_tree,
            "ui.settle": self._on_ui_settle,
            "ui.press": self._on_ui_press,
            "ui.scroll": self._on_ui_scroll,
            "ui.type": self._on_ui_type,
            "nav": self._on_nav,
            "text": self._on_noop,
            "clip.set": self._on_clip_set,
            "clip.enable": self._on_clip_enable,
            "apk.install": self._on_apk_install,
            "apk.cancel": self._on_apk_cancel,
            "drop.start": self._on_drop_start,
            "drop.cancel": self._on_drop_cancel,
            "clip.image.start": self._on_clip_image_start,
            "clip.image.end": self._on_clip_image_end,
            "clip.image.abort": self._on_clip_image_abort,
            "clip.pull": self._on_clip_pull,
            "audio.start": self._on_audio_start,
            "audio.stop": self._on_audio_stop,
            "notify.enable": self._on_notify_enable,
            "notify.open": self._on_notify_open,
            "notify.action": self._on_notify_action,
            "notify.dismiss": self._on_notify_dismiss,
            "notify.snooze": self._on_notify_snooze,
            "notify.fake": self._on_notify_fake,
            "media.command": self._on_media_command,
            "media.choose": self._on_media_choose,
            "fs.list": self._on_fs_list,
            "fs.stat": self._on_fs_stat,
            "fs.digest": self._on_fs_digest,
            "fs.read": self._on_fs_read,
            "fs.thumb": self._on_fs_thumb,
            "fs.write": self._on_fs_write,
            "fs.move": self._on_fs_move,
            "fs.delete": self._on_fs_delete,
            "fs.mkdir": self._on_fs_mkdir,
            "fs.setAttrs": self._on_fs_set_attrs,
            "fs.share": self._on_fs_share,
            "fs.watch": self._on_fs_watch,
            "fs.unwatch": self._on_fs_unwatch,
            "fs.cancel": self._on_fs_cancel,
            # Fake-only conformance hooks (deckctl's paths/switch/kill-path/
            # pong-mode): a real phone ignores these unknown messages.
            "debug.paths": self._on_debug_paths,
            "debug.kill-path": self._on_debug_kill_path,
            "debug.pong": self._on_debug_pong,
        }
        # A phone without DND support keeps phone.dnd unknown (logged once).
        if self.phone.zen.supported:
            handlers["phone.dnd"] = self._on_phone_dnd
        # Likewise an old build has no ringer: state carries none, phone.ringer
        # is an unknown message, and the events log stays silent about it.
        if self.phone.fake_ringer.supported:
            handlers["phone.ringer"] = self._on_phone_ringer
        # And an old build with no volume: no state fields, unknown message.
        if self.phone.fake_volume.supported:
            handlers["phone.volume"] = self._on_phone_volume
        # And a phone that cannot run a hotspot: no state field, unknown message.
        if self.phone.fake_hotspot.supported:
            handlers["phone.hotspot"] = self._on_phone_hotspot
        handlers["phone.wake"] = self._on_phone_wake
        handlers["phone.panel"] = self._on_phone_panel
        handlers["phone.ring"] = self._on_phone_ring
        handlers["phone.ring.stop"] = self._on_phone_ring_stop
        handler = handlers.get(kind)
        if handler is None:
            # An fs.* message this build does not know answers `fs_unknown`
            # (FILES-33), like the phone; anything else is a logged no-reply.
            read_id = _fs_id(msg)
            if isinstance(kind, str) and kind.startswith("fs.") and read_id is not None:
                self._send({"t": "error", "code": "fs_unknown",
                            "message": "this phone does not know that request",
                            "id": read_id})
                return
            if kind not in self._unknown_types:
                self._unknown_types.add(kind)
                sys.stderr.write("fakephone: ignoring unknown message %r\n" % kind)
            return
        handler(msg)

    def _on_ping(self, msg):
        self.phone.events.pong(msg.get("ts"))
        self._send({"t": "pong", "ts": msg.get("ts"), "now": self.phone.clock_us()})

    # -- fake-only path conformance hooks (deckctl) --
    def _on_debug_paths(self, _msg):
        self._send({"t": "paths.list",
                    "paths": list(self._path_conns.keys()),
                    "current": self.hub.current_path if self.hub is not None else None,
                    "session": self.session_id})

    def _on_debug_kill_path(self, msg):
        target = msg.get("path")
        if target in self._path_conns:
            self._inbound.put(("drop", target))

    def _on_debug_pong(self, msg):
        target = msg.get("path")
        mode = msg.get("mode")
        if self.hub is None or target not in self._path_conns:
            return
        if mode == "off":
            self.hub.set_pong_mode(target, True)
        elif mode == "on":
            self.hub.set_pong_mode(target, False)
        elif mode == "delay":
            try:
                self.hub.set_pong_mode(target, max(0, int(msg.get("ms") or 0)))
            except (TypeError, ValueError):
                self.hub.set_pong_mode(target, 0)

    def _on_phone_dnd(self, msg):
        """phone.dnd (docs/design/focus.md): the fake applies the phone's own
        restore rule and reports the mode it holds; a real change sends state."""
        mode = msg.get("mode")
        if mode not in ZEN_MODES:
            self._send_error("bad_request", "phone.dnd needs mode priority|alarms|none|off")
            return
        self.phone.zen.apply_from_mac(mode)
        self.phone.events.dnd(self.phone.zen.name(), self.phone.zen.set_by_mac is not None)
        # Like the real phone, the answer is a new state even when the mode did
        # not move (the person's own DND is left alone but the Mac gets truth).
        self.send_state()
        self._arm_person_dnd()

    def _arm_person_dnd(self):
        """--dnd-person-after: the person turns DND off again on the phone this
        long after a Mac command that left it on. The fake keeps the mode in its
        own memory, as a real phone keeps it in its shell service across a
        session, so a reconnect can prove the Mac does not re-assert."""
        after = self.phone.args.dnd_person_after
        if after <= 0 or self.phone.zen.set_by_mac is None:
            return
        if self._person_dnd_armed or self.phone.person_dnd_done:
            return
        self._person_dnd_armed = True
        self.phone.person_dnd_done = True
        threading.Thread(target=self._person_changes_dnd, args=(after,), daemon=True).start()

    def _person_changes_dnd(self, seconds):
        time.sleep(seconds)
        if self._ending:
            return
        self.phone.zen.person_sets(self.phone.args.dnd_person_mode)
        self.phone.events.dnd(self.phone.zen.name(), False)
        self.send_state()

    def _on_phone_ringer(self, msg):
        """phone.ringer (docs/design/controls.md): one exact mode, never a
        volume; refused while DND is on (the shell control has the same rule)."""
        mode = msg.get("mode")
        error = self.phone.fake_ringer.apply_from_mac(mode, self.phone.zen.name())
        if error == "bad_request":
            self._send_error("bad_request", "phone.ringer needs mode normal|vibrate|silent")
            return
        if error == "dnd_on":
            self._send_error("dnd_on", "phone.ringer needs Do Not Disturb off")
            return
        if error == "unsupported":
            self._send_error("unsupported", "phone.ringer needs the shell service")
            return
        self.phone.events.ringer(self.phone.fake_ringer.mode)
        self.send_state()

    def _on_phone_hotspot(self, msg):
        """phone.hotspot: hotspot.join goes out before the start, as on a real
        phone; --hotspot-fails then answers hotspot_failed."""
        hotspot = self.phone.fake_hotspot
        on = msg.get("on")
        if not isinstance(on, bool):
            self._send_error("bad_request", "phone.hotspot needs on true or false")
            return
        if on:
            if msg.get("share") not in ("wifi", "mobile"):
                self._send_error("bad_request", "phone.hotspot needs share wifi or mobile")
                return
            hotspot.share = msg["share"]
            self._send({"t": "hotspot.join", "ssid": hotspot.SSID.encode("utf-8").hex(),
                        "passphrase": hotspot.PASSPHRASE})
            if hotspot.fails:
                self._send_error("hotspot_failed", "the phone did not start its hotspot")
                return
        hotspot.on = on
        self.phone.events.hotspot(on, hotspot.share if on else None)
        self.send_state()

    def _on_phone_volume(self, msg):
        """phone.volume (docs/PROTOCOL.md "Volume"): clamp to the stream's
        maximum, keep it, and answer with the state the phone now reports."""
        error = self.phone.fake_volume.apply_from_mac(msg.get("level"))
        if error == "bad_request":
            self._send_error("bad_request", "phone.volume needs level")
            return
        if error == "unsupported":
            self._send_error("unsupported", "phone.volume needs the shell service")
            return
        volume = self.phone.fake_volume
        self.phone.events.volume(volume.level, volume.maximum)
        self.send_state()

    def _on_phone_wake(self, _msg):
        """phone.wake: display 0 comes back on and the mirror repaints. The fake
        has no keyguard to keep; it reports the panel state the real phone does."""
        self.phone.screen_state = "on"
        self.phone.events.screen("on")
        for window in self.windows.values():
            if window.mode == "phone":
                window.start(cause="screen-on")
        self.send_state()

    def _on_phone_panel(self, msg):
        """phone.panel (docs/PROTOCOL.md "Phone screen"): the Mac holds the
        mirrored panel off, or gives it back. The fake's screen never sleeps for
        it: the mirror keeps sending frames, and `state.panel` says what the
        panel is doing."""
        off = msg.get("off")
        if not isinstance(off, bool):
            self._send_error("bad_request", "phone.panel needs off: true|false")
            return
        if self.phone.args.panel_refuse:
            self._send_error("unavailable", "this phone can't control its panel")
            return
        self.phone.panel_state = "off" if off else "on"
        state = self.phone.panel_state
        if self.phone.args.panel_delay_ms > 0:
            threading.Thread(target=self._report_panel_later,
                             args=(state, self.phone.args.panel_delay_ms / 1000.0), daemon=True).start()
        else:
            self.phone.events.panel(state)
            self.send_state()
        if off and self.phone.args.panel_ends_after > 0:
            threading.Thread(target=self._end_panel_later,
                             args=(self.phone.args.panel_ends_after,), daemon=True).start()

    def _report_panel_later(self, state, seconds):
        """--panel-delay-ms: the report arrives after the phone's blocking panel
        write/restore. A newer request owns the state by then, so it is dropped."""
        time.sleep(seconds)
        if self.phone.panel_state != state:
            return
        self.phone.events.panel(state)
        self.send_state()

    def _end_panel_later(self, seconds):
        """--panel-ends-after: the person pressed power, so the request ends."""
        time.sleep(seconds)
        if self.phone.panel_state != "off":
            return
        self.phone.panel_state = "on"
        self.phone.events.panel("on")
        # The mirror never stopped for the panel: nothing to resume. A paused
        # one (the panel's own timeout) comes back with the person's press.
        self.send_state()

    def _on_phone_ring(self, msg):
        """phone.ring: the app process rings; the fake answers the same
        ring.state the real phone does (the e2e checks the request arrived)."""
        seconds = int(msg.get("seconds") or 30)
        self.phone.events.ring(max(1, min(30, seconds)))
        self._send({"t": "ring.state", "ringing": True})

    def _on_phone_ring_stop(self, _msg):
        self.phone.events.ring(0)
        self._send({"t": "ring.state", "ringing": False})

    # -- APK install (docs/design/apk.md): acts like pm; a part holding the bytes
    # PD_FAKE_DOWNGRADE fails the commit with INSTALL_FAILED_VERSION_DOWNGRADE.
    def _on_apk_install(self, msg):
        files = msg.get("files") or []
        install_id = msg.get("id")
        if getattr(self, "_apk", None) is not None:
            self._send({"t": "apk.result", "id": install_id, "ok": False, "code": "busy",
                        "message": "another install is running"})
            return
        ok_names = all(isinstance(f, dict) and APK_NAME.match(str(f.get("name", "")))
                       and str(f.get("name")).endswith(".apk") for f in files)
        total = sum(int(f.get("size") or 0) for f in files) if ok_names else 0
        if not files or not ok_names or total <= 0 or total > APK_MAX_BYTES:
            self._send({"t": "apk.result", "id": install_id, "ok": False,
                        "code": "too_large" if total > APK_MAX_BYTES else "bad_request", "message": ""})
            return
        self._apk = {"id": install_id, "files": files, "total": total, "data": bytearray(),
                     "last": 0.0}

    def _on_apk_cancel(self, msg):
        apk = getattr(self, "_apk", None)
        if apk and apk["id"] == msg.get("id"):
            self._apk = None
            self.phone.events.apk(apk["id"], [], False, "cancelled")
            self._send({"t": "apk.result", "id": apk["id"], "ok": False, "code": "cancelled",
                        "message": "cancelled"})

    def _on_apk_data(self, install_id, payload):
        apk = getattr(self, "_apk", None)
        if not apk or apk["id"] != install_id:
            return
        apk["data"] += payload
        got = len(apk["data"])
        now = time.time()
        if got < apk["total"] and now - apk["last"] >= 0.25:
            apk["last"] = now
            self._send({"t": "apk.progress", "id": install_id, "bytes": got})
        if got < apk["total"]:
            return
        self._apk = None
        self._send({"t": "apk.progress", "id": install_id, "bytes": got})
        data, offset, report, code = bytes(apk["data"]), 0, [], None
        for f in apk["files"]:
            part = data[offset:offset + int(f["size"])]
            offset += int(f["size"])
            digest = hashlib.sha256(part).hexdigest()
            report.append({"name": f["name"], "size": len(part), "sha256": digest,
                           "match": digest == str(f.get("sha256", "")).lower()})
            if digest != str(f.get("sha256", "")).lower():
                code = code or "checksum"
            if b"PD_FAKE_DOWNGRADE" in part:
                code = code or "INSTALL_FAILED_VERSION_DOWNGRADE"
        if len(data) > apk["total"]:
            code = "failed"
        sys.stderr.write("fakephone: apk %r %d bytes -> %s\n" % (install_id, len(data), code or "Success"))
        self.phone.events.apk(install_id, report, code is None, code)
        if code:
            self._send({"t": "apk.result", "id": install_id, "ok": False, "code": code,
                        "message": "Downgrade detected" if code.startswith("INSTALL_") else code})
            return
        if not any(a["pkg"] == APK_FAKE_PKG for a in APPS):
            APPS.append({"pkg": APK_FAKE_PKG, "label": APK_FAKE_LABEL, "activity": APK_FAKE_PKG + "/.Main"})
            APPS.sort(key=lambda a: a["label"].lower())
        self._send({"t": "apk.result", "id": install_id, "ok": True, "pkg": APK_FAKE_PKG,
                    "label": APK_FAKE_LABEL, "version": "1.0"})

    # -- file drops (docs/design/dragdrop.md): acts like Downloads/Contigua; a
    # part whose bytes carry PD_FAKE_DOWNSIZE trips the size rule, and the
    # announced sha256 decides the result like the real receiver.
    def _on_drop_start(self, msg):
        drop_id = msg.get("id")
        name = msg.get("name")
        size = msg.get("size")
        sha = msg.get("sha256")
        if getattr(self, "_drop", None) is not None:
            self._send({"t": "drop.result", "id": drop_id, "ok": False, "code": "busy",
                        "message": "another drop is running"})
            return
        if not isinstance(drop_id, int) or isinstance(drop_id, bool) or drop_id <= 0 \
                or not DROP_NAME.match(str(name or "")) \
                or not re.fullmatch(r"[0-9a-f]{64}", str(sha or "")):
            self._send({"t": "drop.result", "id": drop_id, "ok": False, "code": "bad_request",
                        "message": "drop.start needs id, name, size, sha256"})
            return
        if not isinstance(size, int) or isinstance(size, bool) or size <= 0 \
                or size > DROP_MAX_BYTES:
            self._send({"t": "drop.result", "id": drop_id, "ok": False, "code": "too_large",
                        "message": "size must be 1..%d bytes" % DROP_MAX_BYTES})
            return
        target = msg.get("target")
        if target is not None and not (isinstance(target, str) and
                                       len(target.encode("utf-8")) <= 255 and
                                       DROP_TARGET.fullmatch(target)):
            self._send({"t": "drop.result", "id": drop_id, "ok": False, "code": "bad_request",
                        "message": "target must be a package name"})
            return
        index, count = msg.get("index", 1), msg.get("count", 1)
        if not isinstance(index, int) or isinstance(index, bool) \
                or not isinstance(count, int) or isinstance(count, bool) \
                or count < 1 or count > DROP_MAX_BATCH or index < 1 or index > count:
            self._send({"t": "drop.result", "id": drop_id, "ok": False, "code": "bad_request",
                        "message": "index must be 1..count"})
            return
        if int(msg.get("resume") or 0) > 0:
            # The fake keeps no temp between drops, so it answers like a phone
            # with an empty Downloads/Contigua: the Mac starts over at zero.
            sys.stderr.write("fakephone: drop %r resume %r ignored (no temp)\n"
                             % (drop_id, msg["resume"]))
        self._drop = {"id": drop_id, "name": name, "mime": msg.get("mime") or "application/octet-stream",
                      "size": size, "sha": sha, "data": bytearray(), "last": 0.0,
                      "last_progress": 0, "target": target, "index": index, "count": count}
        self.phone.events.drop_start(drop_id, name, target, index, count)
        self.phone._finished_drops.clear()
        self._send({"t": "drop.progress", "id": drop_id, "bytes": 0})

    def _finished(self, drop, code):
        """Remembers [drop] so a tail re-sent after its result is not ignored."""
        self.phone._finished_drops[drop["id"]] = {"name": drop["name"], "size": drop["size"],
                                                  "extra": 0, "reported": False, "code": code}

    def _on_drop_data(self, drop_id, payload):
        drop = getattr(self, "_drop", None)
        if not drop or drop["id"] != drop_id:
            done = self.phone._finished_drops.get(drop_id)
            if done:
                done["extra"] += len(payload)
                if not done["reported"]:
                    done["reported"] = True
                    sys.stderr.write("fakephone: drop %r more bytes than announced "
                                     "(%d > %d)\n" % (drop_id, done["size"] + done["extra"], done["size"]))
                    sys.stderr.flush()
                    self.phone.events.drop(drop_id, [{"name": done["name"],
                                                      "size": done["size"] + done["extra"]}],
                                           False, "too_many_bytes")
            return
        drop["data"] += payload
        got = len(drop["data"])
        mark = got // (8 << 20)
        if mark > drop.get("log_mark", 0):
            drop["log_mark"] = mark
            self.phone.events.drop_progress(drop_id, mark << 20)
        if got > drop["size"]:
            # The real receiver's rule: every byte must fit the announcement.
            self._drop = None
            self._finished(drop, "too_many_bytes")
            sys.stderr.write("fakephone: drop %r more bytes than announced (%d > %d)\n"
                             % (drop_id, got, drop["size"]))
            sys.stderr.flush()
            self.phone.events.drop(drop_id, [{"name": drop["name"], "size": got}],
                                   False, "too_many_bytes")
            # docs/PROTOCOL.md "Drop Mac → phone": more bytes fail the drop.
            self._send({"t": "drop.result", "id": drop_id, "ok": False, "code": "failed",
                        "message": "more bytes than announced"})
            return
        if DROP_FAKE_DOWNSIZE in payload:
            self._drop = None
            self._finished(drop, "too_large")
            sys.stderr.write("fakephone: drop %r tripped PD_FAKE_DOWNSIZE\n" % drop_id)
            self.phone.events.drop(drop_id, [{"name": drop["name"], "size": got}], False, "too_large")
            self._send({"t": "drop.result", "id": drop_id, "ok": False, "code": "too_large",
                        "message": "the file is bigger than the phone's cap"})
            return
        now = time.time()
        if got < drop["size"] and now - drop["last"] >= 0.25:
            drop["last"] = now
            drop["last_progress"] = got
            self._send({"t": "drop.progress", "id": drop_id, "bytes": got})
        if got < drop["size"]:
            return
        if self.phone.args.drop_ack_delay > 0:
            # The confirmation for the tail lands late: the Mac's reader is at
            # EOF by then, and the stale offset must not move it back.
            self._send({"t": "drop.progress", "id": drop_id, "bytes": drop["last_progress"]})
            time.sleep(self.phone.args.drop_ack_delay)
        self._drop = None
        data, sha = bytes(drop["data"]), drop["sha"]
        digest = hashlib.sha256(data).hexdigest()
        ok = digest == sha
        self._finished(drop, "ok" if ok else "checksum")
        sys.stderr.write("fakephone: drop %r %d bytes (%s) -> %s\n"
                         % (drop_id, len(data), drop["name"], "sha ok" if ok else "checksum"))
        if ok:
            fake_path = "/sdcard/Download/Contigua/%s" % drop["name"]
            self.phone.events.drop(drop_id, [{"name": drop["name"], "size": len(data),
                                              "mime": drop["mime"], "sha256": digest,
                                              "match": True}], True, None)
            self._send({"t": "drop.result", "id": drop_id, "ok": True, "path": fake_path})
        else:
            self.phone.events.drop(drop_id, [{"name": drop["name"], "size": len(data),
                                              "sha256": digest, "match": False,
                                              "want": sha}], False, "checksum")
            self._send({"t": "drop.result", "id": drop_id, "ok": False, "code": "checksum",
                        "message": "the file arrived damaged"})

    def _on_drop_cancel(self, msg):
        drop = getattr(self, "_drop", None)
        if drop and drop["id"] == msg.get("id"):
            self._drop = None
            self._finished(drop, "cancelled")
            self.phone.events.drop(drop["id"], [{"name": drop["name"],
                                                 "size": len(drop["data"])}], False, "cancelled")
            self._send({"t": "drop.result", "id": drop["id"], "ok": False, "code": "cancelled",
                        "message": "cancelled"})

    # -- read-only phone files (docs/PROTOCOL.md "Phone files") --
    def _fs_error(self, read_id, error):
        self.phone.events.fs("error", id=read_id, code=error.code)
        self._send({"t": "error", "code": error.code, "message": error.message, "id": read_id})

    def _on_fs_list(self, msg):
        read_id = _fs_id(msg)
        if read_id is None:
            return
        fs = self.phone.fs
        if fs is None:
            return self._fs_error(read_id, FsError("fs_denied", "files are not served"))
        try:
            page = fs.list(msg.get("path"), msg.get("page"))
        except FsError as exc:
            return self._fs_error(read_id, exc)
        reply = {"t": "fs.items", "id": read_id, "page": page["page"], "items": page["items"]}
        if page.get("digest") is not None:
            reply["digest"] = page["digest"]
        self._send(reply)
        self.phone.events.fs("list", id=read_id, items=len(page["items"]),
                             more=page["page"] is not None)

    def _on_fs_digest(self, msg):
        """FILES-35: one reply for at most 64 folders; a file is `not_found`."""
        read_id = _fs_id(msg)
        if read_id is None:
            return
        fs = self.phone.fs
        if fs is None:
            return self._fs_error(read_id, FsError("fs_denied", "files are not served"))
        paths = msg.get("paths")
        if not isinstance(paths, list) or len(paths) > 64 \
                or any(not isinstance(path, str) for path in paths):
            return self._fs_error(read_id, FsError("fs_denied", "bad paths"))
        digests = {}
        try:
            for path in paths:
                try:
                    digests[path] = fs.digest(path)
                except FsError as exc:
                    if exc.code in ("fs_not_found", "fs_not_a_dir"):
                        digests[path] = "not_found"
                    else:
                        raise
        except FsError as exc:
            return self._fs_error(read_id, exc)
        self._send({"t": "fs.digest", "id": read_id, "digests": digests})
        self.phone.events.fs("digest", count=len(digests))

    def _on_fs_stat(self, msg):
        read_id = _fs_id(msg)
        if read_id is None:
            return
        fs = self.phone.fs
        if fs is None:
            return self._fs_error(read_id, FsError("fs_denied", "files are not served"))
        try:
            item = fs.stat(msg.get("path"))
        except FsError as exc:
            return self._fs_error(read_id, exc)
        self._send({"t": "fs.item", "id": read_id, "item": item})
        self.phone.events.fs("stat", id=read_id, dir=item["dir"], size=item["size"])

    def _on_fs_read(self, msg):
        read_id = _fs_id(msg)
        if read_id is None:
            return
        fs = self.phone.fs
        if fs is None:
            return self._fs_error(read_id, FsError("fs_denied", "files are not served"))
        try:
            path = fs.read_plan(msg.get("path"), msg.get("offset"), msg.get("length"),
                                msg.get("etag"))
        except FsError as exc:
            return self._fs_error(read_id, exc)
        job = {"cancel": threading.Event()}
        with self._fs_lock:
            if len(self._fs_jobs) >= 8 or read_id in self._fs_jobs:
                busy = True
            else:
                self._fs_jobs[read_id] = job
                busy = False
        if busy:
            return self._fs_error(read_id, FsError("fs_busy", "too many reads"))
        self.phone.events.fs("read", id=read_id, bytes=msg.get("length"))
        thread = threading.Thread(target=self._run_fs_read,
                                  args=(read_id, path, msg.get("offset"), msg.get("length"), job),
                                  daemon=True)
        job["thread"] = thread
        thread.start()

    def _on_fs_thumb(self, msg):
        thumb_id = _fs_id(msg)
        if thumb_id is None:
            return
        fs = self.phone.fs
        if fs is None:
            return self._fs_error(thumb_id, FsError("fs_denied", "files are not served"))
        try:
            path = fs.resolve(msg.get("path"))
            meta = fs.meta(path)
            if meta["dir"]:
                raise FsError("fs_not_a_dir", "not a file")
            etag = msg.get("etag")
            if isinstance(etag, str) and etag != meta["etag"]:
                raise FsError("fs_stale", "the file changed")
            size = msg.get("size")
            if not isinstance(size, int) or isinstance(size, bool) or size < 1 or size > 4096:
                raise FsError("fs_denied", "size outside 1-4096")
            kind = fs_media_kind(path)
            if kind is None:
                raise FsError("fs_no_thumb", "not an image or a video")
            mode = self.phone.args.fs_thumb_mode
            fixture = self.phone.args.fs_thumb
            if mode == "no_thumb" or not fixture:
                raise FsError("fs_no_thumb", "no thumbnail")
            hold = mode == "hold"
            if mode == "hold_once" and not self._thumb_held_once:
                self._thumb_held_once = True
                hold = True
            hold_name = self.phone.args.fs_thumb_hold_name
            if hold_name and os.path.basename(path) == hold_name:
                # Every ask for this name is held: the VM's R-1 JPEG never
                # answers, so the check can record what the system does.
                hold = True
        except FsError as exc:
            return self._fs_error(thumb_id, exc)
        name = _thumb_name_hash(path)
        job = {"cancel": threading.Event(), "held": hold, "thread": None, "name": name}
        with self._fs_lock:
            if len(self._fs_thumbs) >= 3 or thumb_id in self._fs_thumbs:
                return self._fs_error(thumb_id, FsError("fs_busy", "too many thumbnails"))
            self._fs_thumbs[thumb_id] = job
        thread = threading.Thread(target=self._run_fs_thumb,
                                  args=(thumb_id, job, path, size, kind), daemon=True)
        job["thread"] = thread
        sys.stderr.write("fakephone: fs thumb accept id=%d name=%s\n" % (thumb_id, name))
        sys.stderr.flush()
        thread.start()

    def _run_fs_thumb(self, thumb_id, job, path, size, kind):
        name = job["name"]
        try:
            if job["held"]:
                self.phone.events.fs("thumb.hold", id=thumb_id, name=name)
                job["cancel"].wait(60)
                if job["cancel"].is_set():
                    self.phone.events.fs("thumb.cancelled", id=thumb_id, name=name,
                                         held=True)
                    return
            with self._thumb_lock:
                delay = self.phone.args.fs_thumb_delay_ms
                if delay > 0:
                    # One generator: the delay is inside the lock, so N asks
                    # take N * delay and a queued ask waits its turn.
                    time.sleep(delay / 1000.0)
                fixture = self.phone.args.fs_thumb
                if not fixture:
                    raise FsError("fs_no_thumb", "no thumbnail")
                with open(fixture, "rb") as handle:
                    data = handle.read(MAX_THUMB_BYTES + 1)
                if len(data) > MAX_THUMB_BYTES:
                    raise FsError("fs_no_thumb", "the answer did not fit")
                active = 1
                self.phone.events.fs("thumb", id=thumb_id, name=name, size=size,
                                     bytes=len(data), active=active, mime="image/jpeg")
                if not self.sender.send_bulk(thumb_id,
                                             proto.pack_frame(proto.TYPE_FS_DATA, thumb_id, data)):
                    return
                end = {"t": "fs.thumb.end", "id": thumb_id, "mime": "image/jpeg",
                       "size": len(data), "sha256": hashlib.sha256(data).hexdigest()}
                self.sender.send_bulk(0, proto.pack_json(end))
                self.phone.events.fs("thumb.done", id=thumb_id, name=name,
                                     bytes=len(data), mime="image/jpeg")
                sys.stderr.write("fakephone: fs thumb id=%d %d bytes\n"
                                 % (thumb_id, len(data)))
                sys.stderr.flush()
        except FsError as exc:
            self._fs_error(thumb_id, exc)
        except Exception as exc:  # a thumb that dies is a failed request
            sys.stderr.write("fakephone: fs thumb id=%d failed: %s\n"
                             % (thumb_id, type(exc).__name__))
            sys.stderr.flush()
            self._fs_error(thumb_id, FsError("fs_denied", "the thumbnail failed"))
        finally:
            with self._fs_lock:
                self._fs_thumbs.pop(thumb_id, None)

    def _run_fs_read(self, read_id, path, offset, length, job):
        digest = hashlib.sha256()
        done = 0
        try:
            with open(path, "rb") as handle:
                handle.seek(offset)
                while done < length:
                    if job["cancel"].is_set():
                        self.phone.events.fs("xfer", id=read_id, bytes=done, cancelled=True)
                        return
                    data = handle.read(min(FS_CHUNK, length - done))
                    if not data:
                        raise FsError("fs_stale", "the file shrank")
                    digest.update(data)
                    if not self.sender.send_bulk(read_id,
                                                 proto.pack_frame(proto.TYPE_FS_DATA, read_id, data)):
                        return
                    done += len(data)
                    if self.phone.args.fs_chunk_delay_ms > 0:
                        # A slow reader (e2e cancel): the cancel arrives mid-file.
                        time.sleep(self.phone.args.fs_chunk_delay_ms / 1000.0)
            end = {"t": "fs.read.end", "id": read_id, "size": done,
                   "sha256": digest.hexdigest()}
            self.sender.send_bulk(0, proto.pack_json(end))
            self.phone.events.fs("end", id=read_id, bytes=done)
            sys.stderr.write("fakephone: fs read id=%d %d bytes\n" % (read_id, done))
            sys.stderr.flush()
        except FsError as exc:
            self._fs_error(read_id, exc)
        except Exception as exc:  # a read that dies is a failed request, not a session
            sys.stderr.write("fakephone: fs read id=%d failed: %s\n"
                             % (read_id, type(exc).__name__))
            sys.stderr.flush()
            self._fs_error(read_id, FsError("fs_denied", "the file could not be read"))
        finally:
            with self._fs_lock:
                self._fs_jobs.pop(read_id, None)

    def _on_fs_cancel(self, msg):
        read_id = _fs_id(msg)
        if read_id is None:
            sys.stderr.write("fakephone: fs cancel with no id\n")
            sys.stderr.flush()
            return
        sys.stderr.write("fakephone: fs cancel recv id=%d\n" % read_id)
        sys.stderr.flush()
        write = self._fs_write
        if write is not None and write["id"] == read_id:
            # A cancelled write leaves nothing: the temp goes, no reply follows.
            self._fail_write(write, "cancelled", "cancelled", silent=True)
            self.phone.events.fs("cancel", id=read_id, target="write")
            return
        with self._fs_lock:
            job = self._fs_jobs.get(read_id)
            thumb = self._fs_thumbs.get(read_id)
        if thumb is not None:
            thumb["cancel"].set()
            if self.sender:
                self.sender.cancel_bulk(read_id)
            self.phone.events.fs("cancel", id=read_id, target="thumb",
                                 name=thumb.get("name"))
            sys.stderr.write("fakephone: fs thumb cancel id=%d name=%s\n"
                             % (read_id, thumb.get("name")))
            sys.stderr.flush()
            return
        if job is None:
            return
        job["cancel"].set()
        # The marker first: every FS_DATA line logged after it is a frame the
        # cancel was too late for (at most the one already on the wire).
        sys.stderr.write("fakephone: fs cancel id=%d\n" % read_id)
        sys.stderr.flush()
        if self.sender:
            self.sender.cancel_bulk(read_id)
        self.phone.events.fs("cancel", id=read_id)

    # -- fs.* writes: temp + verify + etag + rename, like the phone ---------
    def _fs_result(self, read_id, item=None, code=None, message=""):
        if code:
            sys.stderr.write("fakephone: fs id=%d %s\n" % (read_id, code))
            sys.stderr.flush()
            self._send({"t": "fs.result", "id": read_id, "ok": False,
                        "code": code, "message": message or code})
        else:
            reply = {"t": "fs.result", "id": read_id, "ok": True}
            if item is not None:
                reply["item"] = item
                reply["etag"] = item.get("etag")
            self._send(reply)

    def _on_fs_write(self, msg):
        read_id = _fs_id(msg)
        if read_id is None:
            return
        fs = self.phone.fs
        if fs is None:
            return self._fs_result(read_id, code="fs_denied", message="files are not served")
        if self._fs_write is not None:
            return self._fs_result(read_id, code="fs_busy", message="another write is running")
        size, sha, etag = msg.get("size"), msg.get("sha256"), msg.get("etag")
        exclusive = msg.get("exclusive") is True
        try:
            target, temp = fs.write_plan(msg.get("path"), size, sha, etag, exclusive)
        except FsError as exc:
            self.phone.events.fs("write", id=read_id, ok=False, code=exc.code)
            return self._fs_result(read_id, code=exc.code, message=exc.message)
        try:
            handle = open(temp, "xb")
        except OSError:
            return self._fs_result(read_id, code="fs_denied", message="could not stage the file")
        self._fs_write = {"id": read_id, "target": target, "temp": temp, "size": size,
                          "sha256": sha, "etag": etag, "exclusive": exclusive,
                          "received": 0,
                          "handle": handle, "digest": hashlib.sha256(),
                          "last": time.time() - 1.0}
        self.phone.events.fs("write.start", id=read_id, size=size)

    def _on_fs_data(self, write_id, payload):
        job = self._fs_write
        if job is None or job["id"] != write_id or not payload:
            return
        if job["received"] + len(payload) > job["size"]:
            self._fail_write(job, "fs_denied", "more bytes than announced")
            return
        try:
            job["handle"].write(payload)
        except OSError:
            self._fail_write(job, "fs_denied", "the write failed")
            return
        job["digest"].update(payload)
        job["received"] += len(payload)
        if self.phone.args.fs_write_delay_ms > 0:
            time.sleep(self.phone.args.fs_write_delay_ms / 1000.0)
        now = time.time()
        if job["received"] == job["size"]:
            self._finish_write(job)
        elif now - job["last"] >= 0.25:
            job["last"] = now
            self._send({"t": "fs.progress", "id": job["id"], "bytes": job["received"]})

    def _finish_write(self, job):
        self._fs_write = None
        try:
            job["handle"].flush()
            os.fsync(job["handle"].fileno())
            job["handle"].close()
        except OSError:
            pass
        self._send({"t": "fs.progress", "id": job["id"], "bytes": job["size"]})
        fs = self.phone.fs
        try:
            item = fs.finish_write(job["target"], job["temp"], job["size"],
                                   job["sha256"], job["etag"], job["exclusive"])
        except FsError as exc:
            self.phone.events.fs("write", id=job["id"], size=job["size"], ok=False,
                                 code=exc.code)
            return self._fs_result(job["id"], code=exc.code, message=exc.message)
        except OSError:
            return self._fs_result(job["id"], code="fs_denied", message="the write failed")
        self.phone.events.fs("write", id=job["id"], size=job["size"], ok=True,
                             name=os.path.basename(job["target"]))
        self._fs_result(job["id"], item=item)

    def _fail_write(self, job, code, message, silent=False):
        if self._fs_write is job:
            self._fs_write = None
        try:
            job["handle"].close()
        except OSError:
            pass
        try:
            os.unlink(job["temp"])
        except OSError:
            pass
        self.phone.events.fs("write", id=job["id"], size=job["received"], ok=False, code=code)
        if not silent:
            self._fs_result(job["id"], code=code, message=message)

    def _on_fs_move(self, msg):
        read_id = _fs_id(msg)
        if read_id is None:
            return
        fs = self.phone.fs
        if fs is None:
            return self._fs_result(read_id, code="fs_denied", message="files are not served")
        try:
            item = fs.move(msg.get("from"), msg.get("to"), msg.get("etag"))
        except FsError as exc:
            self.phone.events.fs("move", id=read_id, ok=False, code=exc.code)
            return self._fs_result(read_id, code=exc.code, message=exc.message)
        except OSError:
            return self._fs_result(read_id, code="fs_denied", message="the move failed")
        self.phone.events.fs("move", id=read_id, ok=True, **{
            "from": msg.get("from"), "to": msg.get("to")})
        self._fs_result(read_id, item=item)

    def _on_fs_share(self, msg):
        """SHARE-37: the phone shares its own file. No app is behind this one."""
        read_id = _fs_id(msg)
        if read_id is None:
            return
        fs = self.phone.fs
        if fs is None:
            return self._fs_result(read_id, code="fs_denied", message="files are not served")
        try:
            meta = fs.stat(msg.get("path"))
            if meta["dir"]:
                raise FsError("fs_denied", "a folder is not shared")
            if isinstance(msg.get("etag"), str) and msg["etag"] != meta["etag"]:
                raise FsError("fs_stale", "the file changed")
        except FsError as exc:
            self.phone.events.fs("share", id=read_id, ok=False, code=exc.code)
            return self._fs_result(read_id, code=exc.code, message=exc.message)
        self.phone.events.fs("share", id=read_id, ok=True, target=msg.get("target"))
        self._fs_result(read_id)

    def _on_fs_delete(self, msg):
        read_id = _fs_id(msg)
        if read_id is None:
            return
        fs = self.phone.fs
        if fs is None:
            return self._fs_result(read_id, code="fs_denied", message="files are not served")
        recursive = bool(msg.get("recursive"))
        try:
            meta = fs.delete(msg.get("path"), recursive, msg.get("etag"))
        except FsError as exc:
            self.phone.events.fs("delete", id=read_id, ok=False, code=exc.code)
            return self._fs_result(read_id, code=exc.code, message=exc.message)
        except OSError:
            return self._fs_result(read_id, code="fs_denied", message="the delete failed")
        self.phone.events.fs("delete", id=read_id, ok=True, dir=bool(meta["dir"]),
                             recursive=recursive, path=msg.get("path"))
        self._fs_result(read_id)

    def _on_fs_mkdir(self, msg):
        read_id = _fs_id(msg)
        if read_id is None:
            return
        fs = self.phone.fs
        if fs is None:
            return self._fs_result(read_id, code="fs_denied", message="files are not served")
        try:
            item = fs.mkdir(msg.get("path"))
        except FsError as exc:
            self.phone.events.fs("mkdir", id=read_id, ok=False, code=exc.code)
            return self._fs_result(read_id, code=exc.code, message=exc.message)
        except OSError:
            return self._fs_result(read_id, code="fs_denied", message="could not create the folder")
        self.phone.events.fs("mkdir", id=read_id, ok=True, path=msg.get("path"))
        self._fs_result(read_id, item=item)

    def _on_fs_watch(self, msg):
        self._fs_watch(msg, on=True)

    def _on_fs_unwatch(self, msg):
        self._fs_watch(msg, on=False)

    def _fs_watch(self, msg, on):
        read_id = _fs_id(msg)
        if read_id is None:
            return
        if self._watcher is None:
            return self._fs_result(read_id, code="fs_denied", message="files are not served")
        paths = msg.get("paths")
        if not isinstance(paths, list) or not all(isinstance(p, str) for p in paths):
            return self._fs_result(read_id, code="fs_denied", message="bad paths")
        try:
            count = self._watcher.watch(paths) if on else self._watcher.unwatch(paths)
        except FsError as exc:
            return self._fs_result(read_id, code=exc.code, message=exc.message)
        except OSError:
            return self._fs_result(read_id, code="fs_denied", message="the watch failed")
        sys.stderr.write("fakephone: watch %s %d\n" % ("on" if on else "off", count))
        sys.stderr.flush()
        self.phone.events.fs("watch", on=on, count=count)
        self._fs_result(read_id)

    def _on_fs_changes(self, paths):
        """One coalesced `fs.changes` for the folders whose contents moved."""
        self.phone.events.fs("changes", count=len(paths))
        try:
            self._send({"t": "fs.changes", "paths": paths})
        except Exception:
            pass

    def _on_fs_set_attrs(self, msg):
        read_id = _fs_id(msg)
        if read_id is None:
            return
        fs = self.phone.fs
        if fs is None:
            return self._fs_result(read_id, code="fs_denied", message="files are not served")
        try:
            item = fs.set_attrs(msg.get("path"), msg.get("mtime"))
        except FsError as exc:
            self.phone.events.fs("setattrs", id=read_id, ok=False, code=exc.code)
            return self._fs_result(read_id, code=exc.code, message=exc.message)
        except OSError:
            return self._fs_result(read_id, code="fs_denied", message="could not set the time")
        self.phone.events.fs("setattrs", id=read_id, ok=True)
        self._fs_result(read_id, item=item)

    def _cancel_fs_reads(self):
        if self._fs_write is not None:
            self._fail_write(self._fs_write, "closed", "the session ended", silent=True)
        with self._fs_lock:
            jobs = list(self._fs_jobs.items())
            thumbs = list(self._fs_thumbs.items())
        for read_id, job in jobs:
            job["cancel"].set()
            if self.sender:
                self.sender.cancel_bulk(read_id)
        for thumb_id, thumb in thumbs:
            thumb["cancel"].set()
            if self.sender:
                self.sender.cancel_bulk(thumb_id)

    # -- clipboard images (docs/design/dragdrop.md): the fake receives like the
    # shell does (cap 8 MiB, one per direction) and logs the outcome.
    def _on_clip_image_start(self, msg):
        clip_id = msg.get("id")
        size = msg.get("size")
        if not isinstance(clip_id, int) or not isinstance(size, int) or size <= 0 \
                or size > (8 * 1024 * 1024) \
                or msg.get("mime") not in ("image/png", "image/jpeg"):
            sys.stderr.write("fakephone: clip.image.start refused (%r %r %r)\n"
                             % (clip_id, msg.get("mime"), size))
            self._clip = None
            return
        self._clip = {"id": clip_id, "mime": msg["mime"], "size": size, "data": bytearray(),
                      "paste": msg.get("paste") is True}

    def _on_clip_data(self, clip_id, payload):
        clip = getattr(self, "_clip", None)
        if not clip or clip["id"] != clip_id:
            return
        clip["data"] += payload
        if len(clip["data"]) > clip["size"]:
            sys.stderr.write("fakephone: clip image %r more bytes than announced\n" % clip_id)
            self._clip = None

    def _on_clip_image_end(self, msg):
        clip = getattr(self, "_clip", None)
        clip_id = msg.get("id")
        if clip and clip["id"] == clip_id:
            self._clip = None
            data = bytes(clip["data"])
            ok = len(data) == clip["size"] and hashlib.sha256(data).hexdigest() == msg.get("sha256")
            digest = hashlib.sha256(data).hexdigest()
            if not ok:
                sys.stderr.write("fakephone: clip.image.end for %r with %d/%s bytes\n"
                                 % (clip["id"], len(data), clip["size"]))
            else:
                self.phone.events.clip_image("rx", "fake-%d.%s" % (clip["id"], "png" if clip["mime"] == "image/png" else "jpg"),
                                             size=len(data), sha256=digest, mime=clip["mime"],
                                             paste=clip.get("paste", False))
                sys.stderr.write("fakephone: clip image %r %d bytes -> %s\n" % (clip["id"], len(data), digest))
            if self.phone.args.clip_done_delay > 0:
                time.sleep(self.phone.args.clip_done_delay)
            if not self.phone.args.no_clip_done:
                self._send({"t": "clip.image.done", "id": clip_id, "ok": ok})
                sys.stderr.write("fakephone: clip.image.done %r ok=%s\n" % (clip_id, ok))
        elif not self.phone.args.no_clip_done:
            # A refused or unknown transfer still gets its answer: no key then.
            self._send({"t": "clip.image.done", "id": clip_id, "ok": False})
            sys.stderr.write("fakephone: clip.image.done %r ok=False (no transfer)\n" % clip_id)

    def _on_clip_image_abort(self, msg):
        clip = getattr(self, "_clip", None)
        if clip and clip["id"] == msg.get("id"):
            self._clip = None
            self.phone.events.clip_image("abort", "clip-%d" % clip["id"])

    def _on_clip_set(self, msg):
        self.phone.events.clip("rx", msg.get("text"))
        # SHARE-38: a copy on one Mac reaches the others whose switch is on.
        for other in self.phone.other_sessions(self):
            if other.clip_gate is True:
                other._send({"t": "clip.set", "text": msg.get("text")})

    def _on_clip_enable(self, msg):
        """The Mac's own clipboard switch: the phone honours it from here on."""
        on = msg.get("on") is True
        self.clip_gate = on
        self.phone.events.clip_gate(on)

    def _on_clip_pull(self, msg):
        """Paste from Phone (SHARE-21): one read, answered once, whatever the
        Mac's clip.enable said; the gate is never touched and nothing else is
        sent. --pull-clip picks what the phone's clipboard holds; the event
        line carries the kind and a size, never the text."""
        seq = msg.get("seq")
        if not isinstance(seq, int) or isinstance(seq, bool):
            self._send({"t": "error", "code": "bad_request", "message": "clip.pull needs a seq"})
            return
        kind = self.phone.args.pull_clip
        if kind == "silent":
            self.phone.events.clip_pull(seq, "silent", 0)
            return
        if self.phone.args.pull_clip_delay > 0:
            time.sleep(self.phone.args.pull_clip_delay)
        want_text = msg.get("text") is not False
        want_image = msg.get("image") is not False
        if kind == "text" and want_text:
            text = self.phone.args.pull_clip_text
            self._send({"t": "clip.pull.result", "seq": seq, "kind": "text", "text": text})
            self.phone.events.clip_pull(seq, "text", len(text.encode("utf-8")))
            return
        if kind == "image" and want_image and self.sender is not None:
            data = FAKE_PULL_PNG if not self.phone.args.pull_clip_image else open(self.phone.args.pull_clip_image, "rb").read()
            self._pull_image_id = getattr(self, "_pull_image_id", 1000) + 1
            image_id = self._pull_image_id
            mime = "image/jpeg" if data[:2] == b"\xff\xd8" else "image/png"
            sender = self.sender
            sender.send_in_order(proto.pack_json({"t": "clip.pull.result", "seq": seq, "kind": "image",
                                                  "id": image_id, "mime": mime, "size": len(data)}))
            for offset in range(0, len(data), 256 * 1024):
                sender.send_in_order(proto.pack_frame(proto.TYPE_CLIP_DATA, image_id, data[offset:offset + 256 * 1024]))
            digest = hashlib.sha256(data).hexdigest()
            sender.send_in_order(proto.pack_json({"t": "clip.image.end", "id": image_id,
                                                  "size": len(data), "sha256": digest}))
            self.phone.events.clip_pull(seq, "image", len(data), sha256=digest)
            return
        if kind in ("text", "image"):
            kind = "none"
        self._send({"t": "clip.pull.result", "seq": seq, "kind": kind})
        self.phone.events.clip_pull(seq, kind, 0)

    def _send_clip_copy(self):
        """--clip-copy: what the person copies on the phone, after --clip-copy-after.
        With the gate off the copy stays on the phone, as on the real phone."""
        time.sleep(self.phone.args.clip_copy_after)
        text = self.phone.args.clip_copy
        if text is None:
            return
        if self.clip_gate is not True:
            self.phone.events.clip_suppressed(len(text))
            return
        self._send({"t": "clip.set", "text": text})
        self.phone.events.clip("tx", text)

    # -- notifications + media (docs/design/notify.md): the Mac's per-session
    # opt-in is what makes the phone post; the phone's own toggle gates it in the
    # app. On opting in the phone posts two notifications, takes one away again
    # and reports its playing session. Titles and texts never reach any log.
    def _on_notify_enable(self, msg):
        on = msg.get("on") is True
        self.phone.events.notify("enable", on=on)
        if not on:
            self._send({"t": "notify.state", "on": False})
            return
        if getattr(self.phone.args, "notify_no_access", False):
            self._send({"t": "notify.state", "on": False, "reason": "no_access"})
            return
        self._send({"t": "notify.state", "on": True})
        if getattr(self.phone.args, "notify_rejoin", False):
            self._on_notify_rejoin()
            return
        if getattr(self.phone.args, "notify_quiet", False):
            # NOTIFY-19: one key, ten posts, only the first alerting.
            self._send_quiet_updates()
            return
        if getattr(self.phone.args, "notify_groups", False):
            # NOTIFY-20: the wire a phone with its group machine sends.
            self._send_group_updates()
            return
        only = getattr(self.phone.args, "notify_only", None)
        media = bool(getattr(self.phone.args, "notify_media", False))
        if only:
            # Any shape can be asked for by id, media ones included (the VM
            # check shows one picture banner at a time).
            posts = [p for p in NOTIFY_POSTS + NOTIFY_SHAPES + NOTIFY_MEDIA_POSTS
                     if p["id"] == only]
        else:
            posts = NOTIFY_POSTS + NOTIFY_SHAPES + (NOTIFY_MEDIA_POSTS if media else [])
        for post in posts:
            live = post.get("live")
            if isinstance(live, dict):
                live = self._live_wire(live)
            wire = dict(post, t="notify.post", when=int(time.time() * 1000), alert=True)
            wire.pop("image", None)
            wire.pop("tick", None)
            wire.pop("removeAfter", None)
            if live is not None:
                wire["live"] = live
            self._send(wire)
            actions = post.get("actions", [])
            self.phone.events.notify("post", id=post["id"], pkg=post["pkg"],
                                     titleLen=len(post["title"]), bodyLen=len(post["text"]),
                                     actions=len(actions),
                                     reply=1 if any(a.get("reply") for a in actions) else 0,
                                     ongoing=1 if post.get("ongoing") or live is not None else 0,
                                     live=1 if live is not None else 0, alert=1)
            if post.get("image"):
                self._send_notify_image(post["id"], post["image"])
            if post.get("tick"):
                self._start_live(post)
            if post.get("removeAfter"):
                self._remove_later(post["id"], post["removeAfter"])
        if not only:
            self._send({"t": "notify.remove", "id": NOTIFY_REMOVE})
            self.phone.events.notify("remove", id=NOTIFY_REMOVE)
        if getattr(self.phone.args, "notify_badge", False):
            self._send_badge_posts()
        if self._media_mode():
            self._send_media()
        else:
            self._send(dict(NOTIFY_MEDIA_STATE, t="media.state"))
            self.phone.events.notify("media.state", playing=NOTIFY_MEDIA_STATE["playing"],
                                     titleLen=len(NOTIFY_MEDIA_STATE["title"]),
                                     durationMs=NOTIFY_MEDIA_STATE["durationMs"])

    def _on_notify_rejoin(self):
        """ISS-5/NOTIFY-1: the active set across a rejoin.

        The first enable posts the two live rows. Their state then moves with
        nothing sent (the outage lost the frames); a later enable — the Mac's
        repeat after a same-session rejoin — answers with what is active now:
        one quiet post per row, then `notify.snapshot` with the ids.
        """
        if self._notify_rejoin is None:
            self._notify_rejoin = {}
            for post in NOTIFY_REJOIN_POSTS:
                live = self._live_wire(post["live"])
                self._notify_rejoin[post["id"]] = {"post": post, "live": live}
                self._send_rejoin_post(post, live, alert=True)
            threading.Thread(target=self._move_notify_rejoin, daemon=True).start()
            return
        active = [row for row in self._notify_rejoin.values() if row["live"] is not None]
        for row in active:
            self._send_rejoin_post(row["post"], row["live"], alert=False)
        ids = [row["post"]["id"] for row in active]
        self._send({"t": "notify.snapshot", "ids": ids})
        self.phone.events.notify("snapshot", ids=len(ids))

    def _move_notify_rejoin(self):
        """The phone's state moves while the wire is down; nothing is sent."""
        time.sleep(NOTIFY_REJOIN_MOVE_AFTER)
        state = self._notify_rejoin
        if state is None or self.sender is None:
            return
        row = state.get("pd-r1")
        if row is not None:
            row["live"] = self._live_wire({"progress": NOTIFY_REJOIN_PROGRESS, "chip": "2 min"})
        ended = state.pop("pd-r2", None)
        self.phone.events.notify("rejoin.move", moved=1 if row is not None else 0,
                                 ended=1 if ended is not None else 0)

    def _send_rejoin_post(self, post, live, alert):
        """One active set entry: a post's shape, alerting only its first time."""
        wire = dict(post, t="notify.post", when=int(time.time() * 1000), alert=alert)
        wire.pop("image", None)
        wire.pop("tick", None)
        wire.pop("removeAfter", None)
        wire["live"] = live
        self._send(wire)
        self.phone.events.notify("post", id=post["id"], pkg=post["pkg"],
                                 titleLen=len(post["title"]), bodyLen=len(post["text"]),
                                 actions=0, reply=0, ongoing=1, live=1,
                                 alert=1 if alert else 0)

    def _send_badge_posts(self):
        """NOTIFY-22: one post with a picture and one without, for an app whose
        icon the fake serves. The delay lets the Mac cache the icon from the
        app list first, so the banner's badge has a source to draw."""
        def run():
            time.sleep(NOTIFY_BADGE_DELAY)
            for post in NOTIFY_BADGE_POSTS:
                if self.sender is None or self._live_stop.is_set():
                    return
                wire = dict(post, t="notify.post", when=int(time.time() * 1000), alert=True)
                wire.pop("image", None)
                self._send(wire)
                self.phone.events.notify("post", id=post["id"], pkg=post["pkg"],
                                         titleLen=len(post["title"]), bodyLen=len(post["text"]),
                                         alert=1)
                if post.get("image"):
                    self._send_notify_image(post["id"], post["image"])
                time.sleep(0.4)

        threading.Thread(target=run, daemon=True).start()

    def _media_mode(self):
        return bool(getattr(self.phone.args, "media", False))

    def _send_quiet_updates(self):
        """NOTIFY-19: one key's first post alerts; the nine updates the phone
        decided Android would not alert for carry `alert: false`. The Mac must
        replace the one delivered banner quietly. Nothing here is text in a log."""
        def run():
            for step in range(NOTIFY_QUIET_POSTS):
                if self.sender is None or self._live_stop.is_set():
                    return
                alert = step == 0
                title = "pd-notify-title-12"
                text = "pd-notify-text-12-%d" % step
                self._send({"t": "notify.post", "id": NOTIFY_QUIET_ID,
                            "pkg": "com.whatsapp", "title": title, "text": text,
                            "when": int(time.time() * 1000), "alert": alert})
                self.phone.events.notify("post", id=NOTIFY_QUIET_ID, pkg="com.whatsapp",
                                         titleLen=len(title), bodyLen=len(text),
                                         alert=1 if alert else 0, step=step)
                time.sleep(NOTIFY_QUIET_INTERVAL)
            # The same app re-posts 100 ms later with nothing new: the Mac's
            # hold supersedes the first post, which must still present.
            time.sleep(NOTIFY_HOLD_GAP)
            self._send({"t": "notify.post", "id": NOTIFY_HOLD_ID, "pkg": "com.whatsapp",
                        "title": "pd-notify-title-17", "text": "pd-notify-text-17",
                        "when": int(time.time() * 1000), "alert": True})
            self.phone.events.notify("post", id=NOTIFY_HOLD_ID, pkg="com.whatsapp",
                                     titleLen=18, bodyLen=18, alert=1, step=0)
            time.sleep(NOTIFY_HOLD_GAP)
            self._send({"t": "notify.post", "id": NOTIFY_HOLD_ID, "pkg": "com.whatsapp",
                        "title": "pd-notify-title-17", "text": "pd-notify-text-17",
                        "when": int(time.time() * 1000), "alert": False})
            self.phone.events.notify("post", id=NOTIFY_HOLD_ID, pkg="com.whatsapp",
                                     titleLen=18, bodyLen=18, alert=0, step=1)
            # A notification the Mac first sees mid-life (or a LOW channel):
            # alert:false on its first post, so it joins the list quietly.
            time.sleep(NOTIFY_HOLD_GAP)
            self._send({"t": "notify.post", "id": NOTIFY_QUIET_ADD_ID, "pkg": "com.whatsapp",
                        "title": "pd-notify-title-18", "text": "pd-notify-text-18",
                        "when": int(time.time() * 1000), "alert": False})
            self.phone.events.notify("post", id=NOTIFY_QUIET_ADD_ID, pkg="com.whatsapp",
                                     titleLen=18, bodyLen=18, alert=0, step=0)
            # Row 6: a download. The bar moves every tick and the text with it
            # ("12 MB of 50 MB" -> ...), the title does not: the five ticks are
            # alert:false, the last post drops the bar and alerts. The fake
            # records the fraction it "saw"; the wire only carries alert.
            time.sleep(NOTIFY_HOLD_GAP)
            for step in range(NOTIFY_PROGRESS_TICKS):
                alert = step == 0
                text = "pd-notify-text-19-%d" % step
                self._send({"t": "notify.post", "id": NOTIFY_PROGRESS_ID, "pkg": "com.android.settings",
                            "title": "pd-notify-title-19", "text": text,
                            "when": int(time.time() * 1000), "alert": alert})
                self.phone.events.notify("post", id=NOTIFY_PROGRESS_ID, pkg="com.android.settings",
                                         titleLen=18, bodyLen=len(text),
                                         alert=1 if alert else 0, progress=20 * (step + 1), step=step)
                time.sleep(NOTIFY_QUIET_INTERVAL)
            text = "pd-notify-text-19-done"
            self._send({"t": "notify.post", "id": NOTIFY_PROGRESS_ID, "pkg": "com.android.settings",
                        "title": "pd-notify-title-19", "text": text,
                        "when": int(time.time() * 1000), "alert": True})
            self.phone.events.notify("post", id=NOTIFY_PROGRESS_ID, pkg="com.android.settings",
                                     titleLen=18, bodyLen=len(text), alert=1, progress=None,
                                     step=NOTIFY_PROGRESS_TICKS)

        threading.Thread(target=run, daemon=True).start()

    @staticmethod
    def _group_hash(pkg, key):
        """The phone's `group` field: 64 bits of SHA-256 over package and key."""
        sha = hashlib.sha256()
        sha.update(b"group")
        for part in (pkg, key):
            sha.update(b"\x00")
            sha.update(part.encode("utf-8"))
        return sha.hexdigest()[:16]

    def _send_group_updates(self):
        """NOTIFY-20 as a phone with its group machine sends it: a child, its
        summary left on the phone, a lone summary, then a child that takes that
        summary away. The group key never reaches the wire, only its hash."""
        def run():
            def post(shape, alert=True):
                pkg, key = shape["pkg"], shape["groupKey"]
                group = self._group_hash(pkg, key)
                self._send({"t": "notify.post", "id": shape["id"], "pkg": pkg,
                            "title": shape["title"], "text": shape["text"],
                            "when": int(time.time() * 1000), "alert": alert,
                            "group": group})
                self.phone.events.notify("post", id=shape["id"], pkg=pkg,
                                         titleLen=len(shape["title"]),
                                         bodyLen=len(shape["text"]), alert=1 if alert else 0,
                                         group=group, summary=1 if shape.get("summary") else 0)

            def wait():
                time.sleep(NOTIFY_GROUP_INTERVAL)
                return self.sender is None or self._live_stop.is_set()

            post(NOTIFY_GROUP_CHILD)
            if wait():
                return
            # The summary of a group with a forwarded child stays on the phone.
            self.phone.events.notify("skip", id=NOTIFY_GROUP_SUMMARY["id"], pkg="com.whatsapp",
                                     summary=1)
            if wait():
                return
            post(NOTIFY_LONE_SUMMARY)
            if wait():
                return
            # A child arrives after the summary: the phone removes the summary
            # first, then forwards the child.
            self._send({"t": "notify.remove", "id": NOTIFY_LONE_SUMMARY["id"]})
            self.phone.events.notify("remove", id=NOTIFY_LONE_SUMMARY["id"])
            post(NOTIFY_LATE_CHILD)

        threading.Thread(target=run, daemon=True).start()

    def _older_phone(self):
        return bool(getattr(self.phone.args, "older_phone", False))

    def _send_media(self):
        """The part 2 shapes in wire order: sessions, state, then the artwork
        once per change. `--older-phone` sends today's media.state only."""
        media = self.phone.media
        if self._older_phone():
            self._send(media.older_state())
            self.phone.events.notify("media.state", playing=True,
                                     titleLen=len(MEDIA_TITLE), durationMs=MEDIA_DURATION_MS)
            return
        self._send(media.sessions_message())
        self.phone.events.media("sessions", n=len(media.rows), chosen=media.chosen)
        self._send(media.state())
        self.phone.events.media("state", key=media.chosen, positionMs=media.position,
                                volume=media.volume, canSeek=1)
        self._send_media_art()

    def _send_media_art(self):
        media = self.phone.media
        if self._older_phone() or media.art_sent_for == media.chosen:
            return
        media.art_sent_for = media.chosen
        media.art_sends += 1
        self._send(media.art_message())
        self.phone.events.media("art", key=media.chosen, w=NOTIFY_IMAGE["w"],
                                h=NOTIFY_IMAGE["h"], size=len(NOTIFY_IMAGE["data"]),
                                sends=media.art_sends)

    def _remove_later(self, notify_id, delay):
        """The app took the picture notification away after a while."""
        def run():
            time.sleep(delay)
            if self.sender is None or self._live_stop.is_set():
                return
            self._send({"t": "notify.remove", "id": notify_id})
            self.phone.events.notify("remove", id=notify_id)

        threading.Thread(target=run, daemon=True).start()

    def _live_wire(self, live):
        """The live object with a chronometer's epoch filled in; no text logs."""
        out = dict(live)
        if out.get("chrono") == "future":
            out["chrono"] = int(time.time() * 1000) + 5 * 60 * 1000
        out.pop("tick", None)
        return out

    def _send_notify_image(self, notify_id, kind):
        """`notify.image` right after the post; bad means over the Mac's cap."""
        if kind == "bad":
            data = b"\\x00" * (NOTIFY_IMAGE_MAX + 1)
            mime, w, h = NOTIFY_IMAGE["mime"], NOTIFY_IMAGE["w"], NOTIFY_IMAGE["h"]
        else:
            data = NOTIFY_IMAGE["data"]
            mime, w, h = NOTIFY_IMAGE["mime"], NOTIFY_IMAGE["w"], NOTIFY_IMAGE["h"]
        self._send({"t": "notify.image", "id": notify_id, "mime": mime, "w": w, "h": h,
                    "data": base64.b64encode(data).decode("ascii")})
        self.phone.events.notify("image", id=notify_id, mime=mime, w=w, h=h, size=len(data),
                                 refused=1 if kind == "bad" else 0)

    def _start_live(self, post):
        """Advance a fake Live Update every 2 s, then end it (a ride's ETA)."""
        if self._live_thread is not None:
            return

        def run():
            progress = post["live"]["progress"]
            for tick in range(NOTIFY_LIVE_TICKS):
                time.sleep(NOTIFY_LIVE_INTERVAL)
                if self._live_stop.is_set() or self.sender is None:
                    return
                progress = min(0.98, progress + 0.15)
                self._post_live(post, progress, "3 min" if tick % 2 == 0 else "2 min")
            time.sleep(NOTIFY_LIVE_INTERVAL)
            if self._live_stop.is_set() or self.sender is None:
                return
            self._live_stop.set()
            self._send({"t": "notify.remove", "id": post["id"]})
            self.phone.events.notify("live.end", id=post["id"])

        self._live_thread = threading.Thread(target=run, daemon=True)
        self._live_thread.start()

    def _post_live(self, post, progress, chip=None):
        """One in-place update, coalesced to at most one per second per id."""
        live = {"progress": round(min(1.0, max(0.0, progress)), 3)}
        if chip:
            live["chip"] = chip
        live_id = post["id"]
        now = time.time()
        with self._live_lock:
            last = self._live_last.get(live_id)
            if last is not None and now - last < 1.0:
                self._live_pending[live_id] = (post, live)
                self._live_flusher_start()
                return
            self._live_last[live_id] = now
        self._send_live_now(post, live)

    def _live_flusher_start(self):
        if self._live_flusher is not None:
            return
        self._live_flusher = threading.Thread(target=self._live_flush_loop, daemon=True)
        self._live_flusher.start()

    def _live_flush_loop(self):
        while not self._live_stop.is_set():
            time.sleep(0.2)
            now = time.time()
            ready = []
            with self._live_lock:
                for live_id, (post, live) in list(self._live_pending.items()):
                    if now - self._live_last.get(live_id, 0) >= 1.0:
                        self._live_pending.pop(live_id, None)
                        self._live_last[live_id] = now
                        ready.append((post, live))
            for post, live in ready:
                try:
                    self._send_live_now(post, live)
                except Exception:
                    return

    def _send_live_now(self, post, live):
        message = {k: v for k, v in post.items()
                   if k not in ("image", "tick", "live", "removeAfter")}
        message.update({"t": "notify.post", "when": int(time.time() * 1000), "live": live,
                        "alert": True})
        self._send(message)
        self.phone.events.notify(
            "live", id=post["id"], progress=int(round(live.get("progress", 0) * 100)),
            chipLen=len(live["chip"]) if live.get("chip") else 0, update=1)

    def _on_notify_action(self, msg):
        # A Mac pressed an advertised action: id, index and the reply's length.
        text = msg.get("text")
        self.phone.events.notify("action", id=msg.get("id"), i=msg.get("i"),
                                 textLen=len(text) if isinstance(text, str) else 0)

    def _on_notify_dismiss(self, msg):
        self.phone.events.notify("dismiss", id=msg.get("id"))

    def _on_notify_snooze(self, msg):
        """NOTIFY-34: the phone takes it away at once and posts it again later."""
        notify_id, ms = msg.get("id"), msg.get("ms")
        post = next((p for p in NOTIFY_POSTS + NOTIFY_SHAPES if p["id"] == notify_id), None)
        if post is None or post.get("ongoing") or not isinstance(ms, int) or not 60000 <= ms <= 172800000:
            self.phone.events.notify("snooze", id=notify_id, refused=1)
            return
        self.phone.events.notify("snooze", id=notify_id, ms=ms)
        self._send({"t": "notify.remove", "id": notify_id})

        def back():
            if self.sender is not None:
                self._send(dict(post, t="notify.post", when=int(time.time() * 1000), alert=True))

        timer = threading.Timer(ms / 1000.0, back)
        timer.daemon = True
        timer.start()

    def _on_notify_fake(self, msg):
        """Test-only hook (deckctl `notify image|live|end`): make the fake phone
        post a picture or advance/finish a Live Update. The real phone decides
        these itself; this is how the e2e drives one deterministically."""
        kind = msg.get("kind")
        notify_id = msg.get("id")
        post = next((p for p in NOTIFY_MEDIA_POSTS if p["id"] == notify_id), None)
        if post is None or kind not in ("image", "live", "end"):
            self._send_error("bad_request", "notify.fake needs a media shape id")
            return
        if kind == "image":
            wire = {k: v for k, v in post.items()
                    if k not in ("image", "tick", "live", "removeAfter")}
            wire.update({"t": "notify.post", "when": int(time.time() * 1000), "alert": True})
            self._send(wire)
            self.phone.events.notify("post", id=post["id"], pkg=post["pkg"],
                                     titleLen=len(post["title"]), bodyLen=len(post["text"]),
                                     actions=0, reply=0, ongoing=0, live=0, alert=1)
            self._send_notify_image(notify_id, "good")
        elif kind == "live":
            try:
                progress = float(msg.get("progress", 0.5))
            except (TypeError, ValueError):
                progress = 0.5
            self._post_live(post, progress, msg.get("chip"))
        else:
            self._send({"t": "notify.remove", "id": notify_id})
            self.phone.events.notify("live.end", id=notify_id)

    def _on_media_command(self, msg):
        """`media.command` from the Mac: log the action and its numbers, apply
        it, and answer with the next media.state (which confirms it)."""
        media = self.phone.media
        action = msg.get("action")
        key = msg.get("key")
        position = msg.get("positionMs")
        level = msg.get("level")
        self.phone.events.media("rx", action=action, key=key,
                                positionMs=position if isinstance(position, int) else -1,
                                level=level if isinstance(level, int) else -1)
        notes = ""
        if not self._media_mode():
            return
        if key and key != media.chosen:
            # A command for a session that is not the chosen one moves nothing.
            self.phone.events.media("rx", action=action, key=key, skipped=1)
            return
        if action == "seek" and isinstance(position, int):
            media.position = max(0, min(position, MEDIA_DURATION_MS))
        elif action == "volume" and isinstance(level, int):
            media.volume = max(0, min(level, MEDIA_MAX_VOLUME))
        elif action in ("play", "pause"):
            media.playing = action == "play"
            for row in media.rows:
                row["playing"] = action == "play" and row["key"] == media.chosen
        elif action in ("next", "prev"):
            notes = "-"
        if self.sender is not None:
            self._send(media.state())
            self.phone.events.media("state", key=media.chosen, positionMs=media.position,
                                    volume=media.volume, canSeek=1)

    def _on_media_choose(self, msg):
        """`media.choose`: the Mac picked a session. An unknown key changes
        nothing, as on the phone."""
        media = self.phone.media
        key = msg.get("key")
        known = any(row["key"] == key for row in media.rows)
        self.phone.events.media("choose", key=key, ok=1 if known else 0)
        if not known:
            return
        media.chosen = key
        media.art_sent_for = None
        if self.sender is None:
            return
        self._send(media.sessions_message())
        self._send(media.state())
        self._send_media_art()

    def _on_notify_open(self, msg):
        # A Mac banner click: the id and where it runs, never any text.
        self.phone.events.notify("open", id=msg.get("id"), target=msg.get("target"),
                                 stream=msg.get("stream"))

    def _on_apps_list(self, _msg):
        apps = sorted(APPS, key=lambda a: a["label"].lower())
        self.phone.apps_list_count += 1
        if self.phone.args.apps_revise and self.phone.apps_list_count > 1:
            apps = revised_apps(apps, set(self.phone.args.apps_drop), self.phone.args.apps_add)
        browsers = set(getattr(self.phone.args, "browser_pkg", None) or [])
        if browsers:
            # `--browser-pkg`: those apps say `browser: true` (WIN-84); every
            # other entry omits the key, as a phone that says nothing does.
            apps = [dict(app, browser=True) if app.get("pkg") in browsers else app
                    for app in apps]
        self._send({"t": "apps", "apps": apps})

    def _on_apps_icon(self, msg):
        pkg = msg.get("pkg", "")
        px = msg.get("px")
        if px is not None:
            try:
                px = int(px)
            except (TypeError, ValueError):
                px = None
        png = self.phone.icon_png(pkg, px)
        reply = {"t": "icon", "pkg": pkg, "png": base64.b64encode(png).decode("ascii")}
        layers = self.phone.icon_layers(pkg, px)
        self.phone.events.icon(pkg, len(png), layers is not None, self.phone.layer_size(px))
        if layers is not None:
            reply["fg"] = layers["fg"]
            reply["bg"] = layers["bg"]
        self._send(reply)

    def _stream_or_error(self, msg):
        stream_id = msg.get("stream")
        window = self.windows.get(stream_id)
        if window is None:
            self._send_error("no_stream", "unknown stream %r" % (stream_id,), stream_id)
        return window

    def _refuse(self, code, state, message=None, **fields):
        """Send a gate refusal and hold the socket until the Mac reads it and
        closes (the same write-then-close shape the real phone uses)."""
        self.phone.events.session(state)
        self._send_error(code, message or ("the phone is not accepting %s" %
                         ("connections" if code == "connections_off" else "new pairings")), **fields)
        while True:
            try:
                if proto.recv_frame(self.sock) is None:
                    break
            except (proto.ProtocolError, OSError):
                break
        return False

    def _send_error(self, code, message=None, stream=None, **fields):
        obj = dict({"t": "error", "code": code}, **fields)
        if message:
            obj["message"] = message
        if stream is not None:
            obj["stream"] = stream
        self._send(obj)

    def _on_link_open(self, msg):
        url = valid_link(msg.get("url"))
        if url is None:
            self._send_error("bad_url", "link.open needs an http, https, geo, tel or mailto URL",
                             msg.get("stream"))
            return
        sys.stderr.write("fakephone: link.open stream %r %s\n" % (msg.get("stream"), url))
        self.phone.events.link(msg.get("stream"), url)
        # The real phone reports the app that took the link; the fake's link
        # target is a stub with no app name, so it names none (the Mac's link
        # window keeps the link's host until an app is reported).
        self._on_window_open(dict(msg, pkg="link"), announce=False)

    LINK_NAVIGATE_SENTENCES = {
        "bad_url": "link.navigate needs an http, https, geo, tel or mailto URL.",
        "no_window": "There is no window %s.",
        "launch_failed": "No app on the phone opens this link.",
        "failed": "The phone could not start the link.",
    }

    def _on_link_navigate(self, msg):
        """Start a link inside an open window (docs/PROTOCOL.md "Links",
        MCP-114): no new window, no new stream, no new VIDEO_CONFIG. The fake's
        link target is a stub, so the window keeps what it names.
        `--navigate-refuse CODE` (or the mode file's navigate-refuse=CODE word)
        answers that code for a valid URL in an open window. The stderr line
        names the stream and the outcome, never the URL."""
        seq = msg.get("seq")
        stream = msg.get("stream")

        def answer(code=None, url=None):
            reply = {"t": "link.navigate", "stream": 0 if stream is None else stream}
            if seq is not None:
                reply["seq"] = seq
            reply["ok"] = code is None
            if code is not None:
                sentence = self.LINK_NAVIGATE_SENTENCES[code]
                reply["code"] = code
                reply["message"] = sentence % (stream,) if "%s" in sentence else sentence
            sys.stderr.write("fakephone: link.navigate stream=%s %s\n"
                             % (reply["stream"], "ok" if code is None else "failed=%s" % code))
            self.phone.events.navigate(stream, url=url, code=code)
            self._send(reply)

        url = valid_link(msg.get("url"))
        if url is None:
            answer("bad_url")
            return
        if stream is None or self.windows.get(stream) is None:
            answer("no_window")
            return
        refusal = mode_value(self.phone.args, "navigate_refuse", ("launch_failed", "failed"))
        if refusal:
            answer(refusal)
            return
        answer(url=url)

    def _on_window_open(self, msg, announce=True):
        stream_id = msg.get("stream")
        if stream_id is None:
            self._send_error("bad_request", "%s needs stream" % msg.get("t"))
            return
        if stream_id in self.windows:
            self._send_error("bad_request", "stream %r already open" % (stream_id,), stream_id)
            return
        w = msg.get("w", SCREEN_W)
        h = msg.get("h", SCREEN_H)
        dpi = msg.get("dpi", SCREEN_DPI)
        mode = "phone" if msg.get("mode") == "phone" else "app"
        if mode == "app" and self.phone.args.window_refuse:
            # A phone that refuses an app's window: the same `error` an
            # unavailable app sends, with no window and no frames, so the
            # Mac's cover must explain it and offer no retry (WIN-11).
            self._send_error(self.phone.args.window_refuse,
                             "the phone refused this app's window", stream_id)
            return
        taken = None
        if mode == "app":
            # An app that runs once, on another Mac: it moves here (WIN-92),
            # unless nobody asked for it just now (WIN-94).
            taken = self.phone.window_elsewhere(self, msg.get("pkg"))
            if taken is not None and msg.get("take") is False:
                sys.stderr.write("fakephone: window.open refused (in_use)\n")
                self.phone.events.window("refused", stream_id, "in_use")
                self._send({"t": "error", "code": "in_use", "message": "another Mac has this app",
                            "stream": stream_id, "name": self.phone.mac_name(taken.session)})
                return
            # Past the phone's cap no app window opens (WIN-32), whichever Mac
            # asks; an app that moves is not one more. The switch forces the
            # same refusal below the cap, for the Mac's cover.
            cap = self.phone.args.max_windows
            forced = self.phone.args.force_too_many_windows and bool(msg.get("newInstance"))
            if forced or (cap is not None and taken is None and self.phone.app_window_count() >= cap):
                sys.stderr.write("fakephone: window.open refused (too_many_windows)\n")
                self.phone.events.window("refused", stream_id, "too_many_windows")
                self._send_error("too_many_windows", "the phone is at its window cap", stream_id)
                return
        if mode == "phone" and self.phone.args.mirror_unavailable:
            # A phone that cannot capture display 0 (docs/PROTOCOL.md
            # "window.open"): the same refusal a pre-14 build sends, with no
            # window and no frames, so the Mac must say why and not retry.
            self._send_error("mirror_unavailable", "this phone can't mirror its screen", stream_id)
            return
        window = WindowStream(self.phone, stream_id, w, h, dpi, mode,
                              pkg=msg.get("pkg"), activity=msg.get("activity"), session=self)
        if taken is not None:
            window.task_id = taken.task_id
        self.windows[stream_id] = window
        if taken is not None:
            taken.session.lose_window(taken, self.phone.mac_name(self))
        self.phone.known_tasks.add(window.task_id)
        if (mode == "app" and self.phone.args.report_task_after > 0
                and not self.phone.report_task_done):
            # One report per fake phone process, so a check can time it against
            # the windows it opened first (WIN-44).
            self.phone.report_task_done = True
            threading.Thread(target=self._report_task_later, args=(window,),
                             daemon=True).start()
        self._send({"t": "window.opened", "stream": stream_id,
                    "displayId": window.display_id, "w": window.w, "h": window.h,
                    "taskId": window.task_id})
        self.phone.tell_the_others(self)
        if announce and window.mode == "app":
            # The display's app is on top: one `window.title` with the app and
            # the task, the way the real phone's watcher sends it. The mirror
            # names the phone, not an app, so it gets none (as before).
            self._send(window.title_message())
        if window.mode == "app" and msg.get("pkg") in self.phone.browser_pkgs():
            # SHARE-26: a streamed browser window's page, without the switch.
            self._push_page_seen(stream_id)
        if (mode == "app" and self.phone.args.label_after_window > 0
                and self.phone.args.label_pkg == msg.get("pkg")):
            mine = [w for w in self.windows.values()
                    if w.mode == "app" and w.pkg == self.phone.args.label_pkg]
            if len(mine) == self.phone.args.label_after_window:
                threading.Thread(target=self._label_later, daemon=True).start()

        # `hold-first-frame` in --mode-file: frame one waits past the Mac's
        # 10 s open bound (MCP-41), so the open answers `opening`.
        delay = self.phone.args.first_frame_delay
        if mode_on(self.phone.args, "hold_first_frame"):
            delay = max(delay, HOLD_FIRST_FRAME_S)
        if delay > 0:
            window.start_after(delay, lambda: self.windows.get(stream_id) is window)
        else:
            window.start(cause="open")
        if mode == "phone" and self.phone.args.rotate_after > 0:
            threading.Thread(target=self._rotate_later, args=(window,), daemon=True).start()
        if mode == "phone" and self.phone.args.screen_off_after > 0:
            threading.Thread(target=self._screen_off_later, args=(window,), daemon=True).start()
        if mode == "phone" and self.phone.args.secure_after > 0:
            threading.Thread(target=self._secure_later, args=(window,), daemon=True).start()

    def _report_task_later(self, window):
        """WIN-44: the app started a task of its own. The fake creates a fresh
        id (not the stream's own) and reports it exactly once.

        With --report-task-pkg it is another app's task arriving in an app
        window (WIN-89): the report names that app and its label, from a
        window of another app; when that app already has a window, the fake
        moves the task there itself, as the phone's redirect does, and the
        report carries `targetStream`."""
        time.sleep(self.phone.args.report_task_after)
        other = self.phone.args.report_task_pkg
        if other:
            sources = [w for w in self.windows.values() if w.mode == "app" and w.pkg != other]
            if not sources:
                return
            window = sources[0]
        elif self.windows.get(window.stream_id) is not window:
            return
        pkg = other or window.pkg
        label = "New tab"
        if other:
            label = next((a["label"] for a in APPS if a["pkg"] == other), other)
        target = None
        if other:
            target = next((w for w in self.windows.values() if w.mode == "app" and w.pkg == other), None)
        task_id = target.task_id if target is not None else self.phone.next_task_id()
        self.phone.known_tasks.add(task_id)
        self._report_source = (window.stream_id, pkg, label)
        message = {"t": "window.task", "stream": window.stream_id,
                   "taskId": task_id, "pkg": pkg, "label": label}
        if target is not None:
            message["targetStream"] = target.stream_id
        self._send(message)
        self.phone.events.task_report(window.stream_id, task_id,
                                      target.stream_id if target is not None else None)

    def _on_window_adopt(self, msg):
        """WIN-46: a window for a task the app started itself."""
        stream_id = msg.get("stream")
        task_id = msg.get("taskId")
        pkg = msg.get("pkg")
        if stream_id is None or task_id is None or not pkg:
            self._send_error("cannot_adopt", "window.adopt needs stream, taskId and pkg", stream_id)
            return
        if stream_id in self.windows:
            self._send_error("bad_request", "stream %r already open" % (stream_id,), stream_id)
            return
        if self.phone.args.refuse_adopt or not self.phone.task_exists(task_id):
            sys.stderr.write("fakephone: window.adopt refused (cannot_adopt)\n")
            self.phone.events.window("refused", stream_id, "cannot_adopt")
            self._send_error("cannot_adopt", "the task could not be moved", stream_id)
            return
        cap = self.phone.args.max_windows
        if cap is not None and self.phone.app_window_count() >= cap:
            self.phone.events.window("refused", stream_id, "cannot_adopt")
            self._send_error("cannot_adopt", "the phone is at its window cap", stream_id)
            return
        w = msg.get("w", SCREEN_W)
        h = msg.get("h", SCREEN_H)
        dpi = msg.get("dpi", SCREEN_DPI)
        window = WindowStream(self.phone, stream_id, w, h, dpi, "app", pkg=pkg, session=self)
        window.task_id = task_id
        # The adopted task keeps the label the report named, so its
        # window.title does not overwrite the Mac's task title with the app's.
        if self._report_source and self._report_source[2]:
            window.task_title = self._report_source[2]
        self.windows[stream_id] = window
        self._send({"t": "window.opened", "stream": stream_id,
                    "displayId": window.display_id, "w": window.w, "h": window.h,
                    "taskId": task_id, "started": "moved"})
        self._send(window.title_message())
        self.phone.events.adopt(stream_id, task_id)
        window.start(cause="adopt")
        if (self.phone.args.moved_to_phone_after > 0 and self._report_source
                and self._report_source[1] == pkg):
            threading.Thread(target=self._move_to_phone_later,
                             args=(self._report_source[0],),
                             daemon=True).start()

    def _move_to_phone_later(self, source_stream):
        """WIN-49: the person opened the streamed app on the phone's screen; the
        same task id changes display and the source stream is left empty."""
        time.sleep(self.phone.args.moved_to_phone_after)
        window = self.windows.pop(source_stream, None)
        if window is None:
            return
        if window._resize_timer is not None:
            window._resize_timer.cancel()
            window._resize_timer = None
        window.stop()
        self.sender.forget_stream(source_stream)
        self._send({"t": "window.closed", "stream": source_stream,
                    "reason": "moved_to_phone"})
        self.phone.events.window("moved_to_phone", source_stream)

    def _rotate_later(self, window):
        """The phone turns to landscape: the mirror turns with it (new VIDEO_CONFIG)."""
        time.sleep(self.phone.args.rotate_after)
        if self.windows.get(window.stream_id) is not window:
            return
        screen_w, screen_h = self.phone.screen
        self.phone.screen = (screen_h, screen_w)
        box = turn_box(window.w, window.h, *self.phone.screen)
        window.w, window.h = mirror_fit(*box + self.phone.screen)
        window.start(cause="rotate")

    def _secure_later(self, window):
        """A secure surface covers display 0: state.secure true and black frames,
        then false and the normal picture again (docs/PROTOCOL.md "Secure screens")."""
        time.sleep(self.phone.args.secure_after)
        if self.windows.get(window.stream_id) is not window or self.phone.secure_state:
            return
        self.phone.secure_state = True
        self.send_state()
        self.phone.events.secure(True)
        window.black_for(5, lambda: self.windows.get(window.stream_id) is window)
        if self.windows.get(window.stream_id) is not window:
            return
        self.phone.secure_state = False
        self.send_state()
        self.phone.events.secure(False)

    def _screen_off_later(self, window):
        """The panel times out: `state.screen off` and no more mirror frames."""
        time.sleep(self.phone.args.screen_off_after)
        if self.windows.get(window.stream_id) is not window or self.phone.screen_state == "off":
            return
        self.phone.screen_state = "off"
        self.phone.events.screen("off")
        for other in self.windows.values():
            if other.mode == "phone":
                other.pause()
        self.send_state()

    # -- task.continue (docs/design/handoff.md): the Mac wants a window for the
    # app in the foreground on the phone. The default foreground is Settings;
    # --handoff-mode stages moved/fresh/nothing so every answer shape is testable.
    def _on_task_continue(self, msg):
        stream_id = msg.get("stream")
        if stream_id is None:
            self._send_error("bad_request", "task.continue needs stream")
            return
        mode = self.phone.args.handoff_mode
        pkg = self.phone.args.foreground_pkg
        if mode == "nothing" or pkg == "none":
            sys.stderr.write("fakephone: nothing continuable in the foreground\n")
            self.phone.events.task_continue(stream_id, mode, None)
            self._send_error("nothing_to_continue", "the phone's screen has nothing to continue",
                             stream_id)
            return
        if stream_id in self.windows:
            self._send_error("bad_request", "stream %r already open" % (stream_id,), stream_id)
            return
        started = "fresh" if mode == "fresh" else "moved"
        sys.stderr.write("fakephone: task.continue stream %r -> %s (%s)\n"
                         % (stream_id, pkg, mode))
        w = msg.get("w", SCREEN_W)
        h = msg.get("h", SCREEN_H)
        dpi = msg.get("dpi", SCREEN_DPI)
        window = WindowStream(self.phone, stream_id, w, h, dpi, "app", pkg=pkg, session=self)
        self.windows[stream_id] = window
        self.phone.events.task_continue(stream_id, mode, started)
        self._send({"t": "window.opened", "stream": stream_id, "displayId": window.display_id,
                    "w": window.w, "h": window.h, "taskId": window.task_id, "started": started})
        window.start(cause="continue")
        # The real phone's title watcher reports the top app of every display;
        # the Mac titles the window ("Settings (FakePhone)") from it.
        self._send(window.title_message())

    # -- task.release (docs/PROTOCOL.md "Continue on Phone", WIN-83): the Mac
    # sends an app, link or handoff window's task back to the phone's own
    # screen. The fake phone has no lock to keep: it moves nothing on a screen
    # and only answers the way the real one does. `--refuse-release` stages the
    # refusal so the Mac's "Couldn't move" line is testable.
    def _on_task_release(self, msg):
        stream_id = msg.get("stream")
        window = self.windows.get(stream_id)
        if window is None:
            self.phone.events.task_release(stream_id, "no_stream")
            self._send_error("no_stream", "unknown stream %r" % (stream_id,), stream_id or 0)
            return
        if window.mode != "app" or self.phone.args.refuse_release:
            sys.stderr.write("fakephone: task.release stream %r refused (cannot_return)\n"
                             % (stream_id,))
            self.phone.events.task_release(stream_id, "cannot_return")
            self._send_error("cannot_return", "the task could not be moved to the phone's screen",
                             stream_id)
            return
        self.windows.pop(stream_id, None)
        if window._resize_timer is not None:
            window._resize_timer.cancel()
            window._resize_timer = None
        window.stop()
        self.sender.forget_stream(stream_id)
        self._send({"t": "window.closed", "stream": stream_id, "reason": "moved_to_phone"})
        self.phone.events.task_release(stream_id, "moved_to_phone")

    # -- task.front (docs/PROTOCOL.md "Foreground app"): one read, no display.
    def _on_task_front(self, msg):
        """Answer the app in front, or null. `--foreground-pkg none` and
        `--handoff-mode nothing` both mean nothing continuable;
        `--ignore-task-front` models a phone that never answers the read."""
        if mode_on(self.phone.args, "ignore_task_front"):
            return
        mode = self.phone.args.handoff_mode
        pkg = self.phone.args.foreground_pkg
        present = mode != "nothing" and pkg != "none"
        seq = msg.get("seq")
        self.phone.events.task_front(seq, present)
        reply = {"t": "task.front", "pkg": pkg if present else None}
        if seq is not None:
            reply["seq"] = seq
        # PANEL-30 (#443): a Custom Tab on the front app's task is a browser
        # in front, though `pkg` stays the task's own app.
        if present and (self.phone.custom_tab() or pkg in self.phone.browser_pkgs()):
            reply["browser"] = True
        self._send(reply)

    # -- page.front (docs/PROTOCOL.md "Current webpage", WIN-84): the page a
    # browser window shows. The fake phone has no browser: `--page-url` is the
    # page every browser window "shows"; without it the tab has none
    # (`--page-code`, default no_page). `--ignore-page-front` never answers.
    #
    # With no `stream` (PANEL-30) it reads Display 0, the phone's own screen,
    # and is gated like a real phone: the page-read switch off answers
    # `disabled`, a locked phone (the default; `--unlocked` lifts it)
    # `locked`, a dark screen (`--screen-off`) `screen_off`; then `--page-url`
    # (with `--page-title`) or `--page-code`.
    def _on_page_front(self, msg):
        if mode_on(self.phone.args, "ignore_page_front"):
            return
        seq = msg.get("seq")
        stream = msg.get("stream")
        url = getattr(self.phone.args, "page_url", None)
        page_code = getattr(self.phone.args, "page_code", None) or "no_page"
        if stream is None:
            if not self.phone.page_reading:
                reply = {"t": "page.front", "ok": False, "code": "disabled"}
            elif self.phone.locked:
                reply = {"t": "page.front", "ok": False, "code": "locked"}
            elif self.phone.screen_state == "off":
                reply = {"t": "page.front", "ok": False, "code": "screen_off"}
            elif url:
                reply = {"t": "page.front", "ok": True, "url": url, "exact": True}
                title = getattr(self.phone.args, "page_title", None)
                if title:
                    reply["title"] = title[:120]
            else:
                reply = {"t": "page.front", "ok": False, "code": page_code}
        elif stream not in self.windows:
            reply = {"t": "page.front", "ok": False, "code": "no_window"}
        elif url:
            reply = {"t": "page.front", "ok": True, "url": url, "exact": True}
        else:
            reply = {"t": "page.front", "ok": False, "code": page_code}
        if seq is not None:
            reply["seq"] = seq
        self.phone.events.page_front(seq, stream, reply["ok"], reply.get("code"))
        self._send(reply)

    # -- page.enable (SET-DEV-27): the Mac flipped the phone's page-read
    # switch. The phone stores it (for every later session, like the real
    # phone's preference) and answers with `page.state`.
    def _on_page_enable(self, msg):
        on = msg.get("on") is True
        was = self.phone.page_reading
        self.phone.page_reading = on
        self.phone.events.page_state(on, "enable")
        self._send({"t": "page.state", "on": on})
        if on and not was:
            # SHARE-26: switching on pushes the open page at once.
            self._push_page_seen(None)

    # -- page.seen (docs/PROTOCOL.md "Current webpage" item 7, SHARE-26): the
    # phone's push of a page the person viewed. The fake phone has no browser
    # and no task listener: with `--page-url` it pushes that page for its own
    # screen when the page-read switch is on at welcome or turns on, while
    # unlocked (`--unlocked`) and lit; and for a `--browser-pkg` app window
    # when it opens. `--page-title` rides along. Never a repeat per target.
    def _push_page_seen(self, stream):
        url = getattr(self.phone.args, "page_url", None)
        if not url:
            return
        if stream is None and (not self.phone.page_reading or self.phone.locked
                               or self.phone.screen_state == "off"):
            return
        key = "phone" if stream is None else stream
        seen = self.__dict__.setdefault("_pages_seen", {})
        if seen.get(key) == url:
            return
        seen[key] = url
        message = {"t": "page.seen", "url": url}
        title = getattr(self.phone.args, "page_title", None)
        if title:
            message["title"] = title[:120]
        if stream is not None:
            message["stream"] = stream
        self.phone.events.page_seen(stream)
        self._send(message)

    # -- docs/PROTOCOL.md "UI tree" item 12: a locked mirror, a secure display.
    UI_REFUSALS = {
        "locked": "The phone is locked: the Phone Mirror shows only its lock screen.",
        "secure": "A secure window is on this display: its content is not read.",
    }

    def _ui_refusal(self, stream):
        """`--ui-refuse CODE` (or the mode file's `ui-refuse=CODE`): `locked`
        refuses the Phone Mirror's ui.tree, ui.press, ui.type and ui.scroll as a locked
        phone does (MCP-119) and leaves app windows alone; `secure` refuses
        every window's, as a display showing a FLAG_SECURE window does
        (MCP-120). None when the request goes on. The fake reports itself
        locked from the start, so the refusal is opt-in, never the default."""
        code = mode_value(self.phone.args, "ui_refuse", self.UI_REFUSALS)
        if not code:
            return None
        window = self.windows.get(stream)
        if code == "locked" and window is not None and window.display_id != 0:
            return None
        return code

    # -- ui.tree (docs/PROTOCOL.md "UI tree", WIN-79): the display's a11y tree.
    def _on_ui_tree(self, msg):
        """Answer with the trimmed tree a real phone sends. `--ignore-ui-tree`
        models a phone that cannot read one (the tool must say so, not hang)."""
        if self.phone.args.ignore_ui_tree:
            return
        stream = msg.get("stream")
        seq = msg.get("seq")
        refusal = self._ui_refusal(stream)
        if refusal:
            reply = {"t": "ui.tree", "stream": stream, "ok": False, "code": refusal,
                     "message": self.UI_REFUSALS[refusal]}
            if seq is not None:
                reply["seq"] = seq
            print("fakephone: ui.tree stream=%s failed=%s" % (stream, refusal), file=sys.stderr)
            self._send(reply)
            return
        window = self.windows.get(stream)
        w = window.w if window is not None else SCREEN_W
        h = window.h if window is not None else SCREEN_H
        display = window.display_id if window is not None else 0
        box_label = [0, int(h * 0.05), w, int(h * 0.15)]
        box_button = [int(w * 0.1), int(h * 0.6), int(w * 0.9), int(h * 0.7)]
        box_password = [int(w * 0.1), int(h * 0.75), int(w * 0.9), int(h * 0.85)]

        def at(box):
            return [round((box[0] + box[2]) / 2.0 / max(w, 1), 3),
                    round((box[1] + box[3]) / 2.0 / max(h, 1), 3)]

        box_search = [int(w * 0.1), int(h * 0.16), int(w * 0.9), int(h * 0.22)]
        box_list = [0, int(h * 0.25), w, int(h * 0.55)]

        def list_row(n):
            # Three rows fit the list's 30% of the display: rows 1…3 at first,
            # 4…8 below it; a ui.scroll moves the window over them (MCP-118).
            pos = n - self._list_top
            if 1 <= pos <= 3:
                box = [0, int(h * (0.15 + 0.1 * pos)), w, int(h * (0.25 + 0.1 * pos))]
                return {"k": 11 + n, "pk": 11, "l": 0, "role": "TextView", "text": "Row %d" % n,
                        "id": "row%d" % n, "box": box, "at": at(box), "click": True}
            return {"k": 11 + n, "pk": 11, "l": 0, "role": "TextView", "text": "Row %d" % n,
                    "id": "row%d" % n, "click": True, "off": True,
                    "where": "above" if pos < 1 else "below"}

        # `k` is each node's key (PROTOCOL.md "UI tree" item 9, MCP-71): the same
        # node keeps it in every read. `pk` names the parent's key; `p` (its
        # row) is filled in once the rows are final.
        nodes = [
            {"k": 1, "l": 0, "role": "TextView", "text": "Fake phone screen",
             "box": box_label, "at": at(box_label)},
            {"k": 2, "pk": 1, "l": 0, "role": "Button", "text": "Continue",
             "id": "continue", "box": box_button, "at": at(box_button), "click": True},
            # A password field carries no text at all, only that it is one.
            {"k": 3, "pk": 1, "l": 0, "role": "EditText", "pwd": True, "edit": True,
             "box": box_password, "at": at(box_password)},
            # An empty search field shows its hint, never as text (MCP-104); it
            # holds the active layer's input focus (MCP-105).
            # Text typed into it (`ui.type`) shows in the hint's place.
            dict({"k": 9, "pk": 1, "l": 0, "role": "EditText",
                  "id": "search", "edit": True, "focus": True, "box": box_search, "at": at(box_search)},
                 **({"text": self._typed[stream]} if self._typed.get(stream)
                    else {"hint": True, "hintText": "Search"})),
            # A list with rows below the display (MCP-106).
            {"k": 11, "pk": 1, "l": 0, "role": "RecyclerView", "scroll": True,
             "box": box_list, "at": at(box_list)},
        ] + [list_row(n) for n in range(1, 9)] + [
            # Below the display (a cart's lower rows): left out unless `offscreen`.
            {"k": 4, "pk": 1, "l": 0, "role": "TextView", "text": "Below the fold", "off": True,
             "where": "below"},
        ]
        # The variant's reads count from when it is switched on (`--mode-file`).
        variant = mode_on(self.phone.args, "tree_variant")
        self._tree_reads = self._tree_reads + 1 if variant else 0
        if variant:
            # A heading (MCP-72), a button under a banner's close button drawn
            # after it (MCP-73: `covered` is the banner's `k`), and from the
            # second read on the Continue button is gone: k 2 is never reused.
            box_heading = [0, int(h * 0.16), w, int(h * 0.2)]
            box_offer = [int(w * 0.1), int(h * 0.9), int(w * 0.9), int(h * 0.95)]
            box_banner = [0, int(h * 0.88), w, int(h * 0.97)]
            nodes += [
                {"k": 5, "pk": 1, "l": 0, "role": "TextView", "text": "Settings", "heading": True,
                 "box": box_heading, "at": at(box_heading)},
                {"k": 6, "pk": 1, "l": 0, "role": "Button", "text": "Accept offer", "click": True,
                 "box": box_offer, "at": at(box_offer), "covered": 7},
                {"k": 7, "l": 0, "role": "ImageButton", "desc": "Close banner", "click": True,
                 "box": box_banner, "at": at(box_banner)},
            ]
            if self._tree_reads >= 2:
                nodes = [n for n in nodes if n["k"] != 2]
        # --settle-loading models a skeleton screen: a spinner row marked loading,
        # and the reply says the tree is still loading (MCP-103).
        loading = mode_on(self.phone.args, "settle_loading")
        if loading:
            box_spinner = [int(w * 0.45), int(h * 0.32), int(w * 0.55), int(h * 0.38)]
            nodes.append({"k": 8, "pk": 1, "l": 0, "role": "ProgressBar",
                          "box": box_spinner, "at": at(box_spinner), "loading": True})
        # `clipped-tree` models a node the display clips (MCP-116): its box here
        # is the visible part, and the row says only part of it is on screen.
        if mode_on(self.phone.args, "clipped-tree"):
            box_clipped = [int(w * 0.6), int(h * 0.56), w, int(h * 0.62)]
            nodes.append({"k": 40, "pk": 1, "l": 0, "role": "TextView", "text": "Clipped row",
                          "box": box_clipped, "at": at(box_clipped), "clipped": True})
        layers = [{"i": 0, "title": window.pkg if window is not None else None,
                   "type": "app", "active": True}]
        # --keyboard: the keyboard is up, a second layer that does not have
        # input focus, so its key carries no `focus` (MCP-105).
        if mode_on(self.phone.args, "keyboard"):
            box_key = [int(w * 0.9), int(h * 0.95), w, h]
            layers.append({"i": 1, "title": "Keyboard", "type": "ime"})
            nodes.append({"k": 10, "l": 1, "role": "Button", "desc": "Enter",
                          "click": True, "box": box_key, "at": at(box_key)})
        # The phone's latest read holds every node, the off ones too, so a
        # ui.press on one answers off_screen, not gone (item 8).
        row_of = {n["k"]: index for index, n in enumerate(nodes)}
        for index, node in enumerate(nodes):
            node["i"] = index
            parent = node.pop("pk", None)
            if parent in row_of:
                node["p"] = row_of[parent]
        self._tree_latest = {n["k"]: dict(n) for n in nodes}
        nodes, omitted = self._tree_shown(nodes, msg.get("offscreen") is True)
        self.phone.events.ui_tree(stream, len(nodes))
        reply = {
            "t": "ui.tree",
            "stream": stream,
            "ok": True,
            "displayId": display,
            "size": [w, h],
            "truncated": False,
            "layers": layers,
            "nodes": nodes,
            "omitted": omitted,
        }
        if loading:
            reply["loading"] = True
        if seq is not None:
            reply["seq"] = seq
        self._send(reply)

    @staticmethod
    def _tree_shown(nodes, offscreen):
        """MCP-106 (item 9): leave out the `off` rows unless `offscreen`, give a
        kept scrollable row `hidden: [before, after]` and count the left-out
        rows. Rows are renumbered in reading order; `p` follows its row.
        `nodes` is the full read, in reading order, `p` naming its `i`."""
        if offscreen:
            return [dict(n) for n in nodes], 0
        by_i = {n["i"]: n for n in nodes}

        def ancestors(node):
            p = node.get("p")
            while p is not None:
                yield p
                p = by_i[p].get("p")

        hidden = {}  # a scrollable row's i -> [before, after]
        for node in nodes:
            for a in ancestors(node):
                if not by_i[a].get("scroll") or by_i[a].get("off"):
                    continue
                count = hidden.setdefault(a, [0, 0, False])
                if node.get("off"):
                    count[1 if count[2] else 0] += 1
                else:
                    count[2] = True
        kept = [n for n in nodes if not n.get("off")]
        index = {n["i"]: i for i, n in enumerate(kept)}
        out = []
        for node in kept:
            row = dict(node)
            row["i"] = index[node["i"]]
            parent = next((a for a in ancestors(node) if a in index), None)
            row.pop("p", None)
            if parent is not None:
                row["p"] = index[parent]
            before, after, _ = hidden.get(node["i"], [0, 0, False])
            if before or after:
                row["hidden"] = [before, after]
            out.append(row)
        return out, len(nodes) - len(kept)

    # -- ui.press (docs/PROTOCOL.md "UI tree" item 8): press a row by its key.
    def _on_ui_press(self, msg):
        """Press the latest tree's row `k` at its `at`: a touch down/up event,
        then the row's box, point, role and text. `gone` for a key the latest
        tree lacks, `off_screen` for an `off` row, `covered` for a covered row
        (--tree-variant's offer button), and with `--relabel` the Continue
        button reads "Continue later" now, so the tree's `expect` is `changed`."""
        seq = msg.get("seq")
        stream = msg.get("stream")

        def answer(body):
            reply = {"t": "ui.press", "stream": 0 if stream is None else stream}
            if seq is not None:
                reply["seq"] = seq
            reply.update(body)
            print("fakephone: ui.press stream=%s %s" % (
                reply["stream"], "pressed" if body.get("ok") else "failed=%s" % body.get("code")),
                file=sys.stderr)
            self._send(reply)

        def refuse(code, message, **extra):
            body = {"ok": False, "code": code, "message": message}
            body.update(extra)
            answer(body)

        if stream is None or self.windows.get(stream) is None:
            refuse("no_window", "There is no window %r." % (stream,))
            return
        refusal = self._ui_refusal(stream)
        if refusal:
            refuse(refusal, self.UI_REFUSALS[refusal])
            return
        node = self._tree_latest.get(msg.get("k"))
        if node is None:
            refuse("gone", "That element is no longer on the screen.")
            return
        if node.get("off") or "at" not in node:
            refuse("off_screen", "That element is off screen.")
            return
        text = node.get("text")
        if mode_on(self.phone.args, "relabel") and node.get("text") == "Continue":
            text = "Continue later"
        now = "Continue later" if text != node.get("text") else self._press_label(node)
        expect = msg.get("expect")
        if expect is not None and expect != now:
            refuse("changed", "That element now reads differently.", now=now)
            return
        if "covered" in node:
            refuse("covered", "Something is drawn over that element.", coveredBy=node["covered"])
            return
        hold = min(3000, max(0, int(msg.get("holdMs") or 0)))
        nx, ny = node["at"]
        self.phone.events.input("touch")
        self.phone.events.touch(stream, 0, 0, nx, ny)
        if hold:
            time.sleep(hold / 1000.0)
        self.phone.events.touch(stream, 1, 0, nx, ny)
        body = {"ok": True, "box": node["box"], "at": node["at"], "role": node["role"]}
        if text is not None:
            body["text"] = text
        if node.get("desc") is not None:
            body["desc"] = node["desc"]
        answer(body)

    def _press_label(self, node):
        """The label `expect` is checked against (item 8): a field's description,
        else its view id, never its text; any other row's text, else its
        description, else the first on-screen row under it with either, where a
        field and the rows under it give none."""
        if node.get("edit"):
            return node.get("desc") or node.get("id") or ""
        own = node.get("text") or node.get("desc")
        if own:
            return own
        under, fields = {node["i"]}, set()
        for row in sorted(self._tree_latest.values(), key=lambda n: n["i"]):
            if row.get("p") not in under:
                continue
            under.add(row["i"])
            if row.get("edit") or row.get("p") in fields:
                fields.add(row["i"])
            elif not row.get("off") and (row.get("text") or row.get("desc")):
                return row.get("text") or row.get("desc")
        return ""

    # -- ui.scroll (docs/PROTOCOL.md "UI tree" item 11): an accessibility scroll.
    LIST_ROWS = 8
    LIST_PAGE = 3

    def _on_ui_scroll(self, msg):
        """Scroll the fake list (k 11) one page of three rows `forward` or
        `backward`, `moved: false` at its end; `show` brings a list row (k 12…19)
        on screen, `moved: false` for a row or node already there. A key the
        latest tree lacks is `gone`; forward/backward on a node that is no list,
        or an unknown action, is `not_supported`. Injects no touch."""
        seq = msg.get("seq")
        stream = msg.get("stream")
        k = msg.get("k")
        action = msg.get("action")
        word = action if action in ("forward", "backward", "show") else "other"

        def answer(body):
            reply = {"t": "ui.scroll", "stream": 0 if stream is None else stream}
            if seq is not None:
                reply["seq"] = seq
            reply.update(body)
            print("fakephone: ui.scroll stream=%s action=%s %s" % (
                reply["stream"], word,
                "moved=%s" % body["moved"] if body.get("ok") else "failed=%s" % body.get("code")),
                file=sys.stderr)
            self.phone.events.ui_scroll(reply["stream"], k, word, moved=body.get("moved"),
                                        code=body.get("code"))
            self._send(reply)

        def refuse(code, message):
            answer({"ok": False, "code": code, "message": message})

        if stream is None or self.windows.get(stream) is None:
            refuse("no_window", "There is no window %r." % (stream,))
            return
        guard = self._ui_refusal(stream)
        if guard:
            refuse(guard, self.UI_REFUSALS[guard])
            return
        node = self._tree_latest.get(k)
        if node is None:
            refuse("gone", "That element is no longer on the screen.")
            return
        last_top = self.LIST_ROWS - self.LIST_PAGE
        top = self._list_top
        if action in ("forward", "backward"):
            if not node.get("scroll"):
                refuse("not_supported", "That element does not scroll.")
                return
            if action == "forward":
                top = min(last_top, top + self.LIST_PAGE)
            else:
                top = max(0, top - self.LIST_PAGE)
        elif action == "show":
            row = k - 11 if isinstance(k, int) and 12 <= k <= 11 + self.LIST_ROWS else None
            if row is not None:
                if row - top < 1:
                    top = row - 1
                elif row - top > self.LIST_PAGE:
                    top = row - self.LIST_PAGE
        else:
            refuse("not_supported", "ui.scroll takes forward, backward or show.")
            return
        moved = top != self._list_top
        self._list_top = top
        answer({"ok": True, "moved": moved})

    # -- ui.type (docs/PROTOCOL.md "UI tree" item 10): type into the focused field.
    UI_TYPE_SENTENCES = {
        "no_field": "Window %s has no focused text field. Tap the field first.",
        "not_supported": "The focused field on window %s can't take this text: type only letters, "
                         "digits and symbols a keyboard has, or pass clear: true to replace what is there.",
        "no_window": "There is no window %s.",
        "busy": "The last accessibility request is still running.",
        "failed": "The focused field on window %s refused the text.",
    }

    # S3: a call that already passed `clear` is not told to pass it again — the
    # way through is plain keyboard characters.
    UI_TYPE_CLEARED_SENTENCE = ("The focused field on window %s can't take non-keyboard characters: "
                                "type only plain letters, digits and symbols a keyboard has "
                                "(no accents or emoji).")

    def _on_ui_type(self, msg):
        """Type into the fake's focused field, which takes set text: printable
        ASCII goes as keys (one key input each), anything else as set text;
        `clear` replaces, and `submit` sends it and empties the field.
        `--type-refuse CODE` answers that code and types
        nothing. Logs `type` with the character count, `via` and `entry`,
        never the text, and touches no clipboard (MCP-110)."""
        seq = msg.get("seq")
        stream = msg.get("stream")
        text = msg.get("text")
        characters = len(text) if isinstance(text, str) else 0

        def answer(body):
            reply = {"t": "ui.type", "stream": 0 if stream is None else stream}
            if seq is not None:
                reply["seq"] = seq
            reply.update(body)
            print("fakephone: ui.type stream=%s characters=%d %s" % (
                reply["stream"], characters,
                "via=%s" % body["via"] if body.get("ok") else "failed=%s" % body.get("code")),
                file=sys.stderr)
            self._send(reply)

        def refuse(code, message=None):
            sentence = message or self.UI_TYPE_SENTENCES[code]
            self.phone.events.ui_type(stream, characters, code=code)
            answer({"ok": False, "code": code,
                    "message": sentence % (stream,) if "%s" in sentence else sentence})

        if stream is None or self.windows.get(stream) is None:
            refuse("no_window")
            return
        guard = self._ui_refusal(stream)
        if guard:
            refuse(guard, self.UI_REFUSALS[guard])
            return
        refusal = mode_value(self.phone.args, "type_refuse", self.UI_TYPE_SENTENCES)
        if refusal:
            # A field that takes no set text and a call that already cleared
            # (S3): the sentence names the keyboard, never `clear: true` again.
            cleared = refusal == "not_supported" and msg.get("clear") is True
            refuse(refusal, self.UI_TYPE_CLEARED_SENTENCE if cleared else None)
            return
        if not characters or characters > 2000:
            refuse("failed")
            return
        keys = all(0x20 <= ord(c) <= 0x7E for c in text)
        clear = msg.get("clear") is True
        # The fake's field takes set text, so clear always sets it whole.
        via = "keys" if keys and not clear else "set_text"
        entry = "replaced" if clear else "inserted"
        # One input per key or set, counted as "type": the counters carry no keycode.
        for _ in (text if via == "keys" else "x"):
            self.phone.events.input("type")
        submit = msg.get("submit") is True
        if submit:
            self.phone.events.input("type")
        self._typed[stream] = "" if submit else (text if clear else self._typed.get(stream, "") + text)
        self.phone.events.ui_type(stream, characters, via=via, entry=entry)
        answer({"ok": True, "entry": entry, "via": via, "characters": characters})

    # -- ui.settle (docs/PROTOCOL.md "UI tree" §7): the display's quiet watch.
    def _on_ui_settle(self, msg):
        """Answer settled after `--settle-ms`, or still-changing per the settle
        flags. `--ignore-ui-settle` models a phone that cannot watch a display."""
        if mode_on(self.phone.args, "ignore_ui_settle"):
            return
        seq = msg.get("seq")
        stream = msg.get("stream")
        if stream is None:
            # As the phone: a settle with no stream answers stream 0, no_window.
            self._send_ui_settle(0, seq, {"ok": False, "code": "no_window",
                                          "message": "There is no window to settle."})
            return
        window = self.windows.get(stream)
        if window is None:
            self._send_ui_settle(stream, seq, {"ok": False, "code": "no_window",
                                               "message": "There is no window %r." % (stream,)})
            return
        # One settle per display (item 6, MCP-115): a second on the same
        # display is busy; one on another display runs beside it.
        display = window.display_id
        with self._ui_settling_lock:
            busy = display in self._ui_settling
            if not busy:
                self._ui_settling.add(display)
        if busy:
            self._send_ui_settle(stream, seq, {"ok": False, "code": "busy",
                                               "message": "A settle on this display is still running."})
            return
        # Item 7's clamps: timeoutMs 200-10000, quietMs 100-2000 and then at
        # most timeoutMs (MCP-81). The answer time is --settle-ms; a display
        # that would settle only after the timeout answers changes at it.
        timeout = min(10000, max(200, int(msg.get("timeoutMs") or 2000)))
        quiet = min(timeout, min(2000, max(100, int(msg.get("quietMs") or 300))))
        print("fakephone: ui.settle stream=%s quiet_ms=%d timeout_ms=%d" % (stream, quiet, timeout),
              file=sys.stderr)
        if mode_on(self.phone.args, "never_settle") or int(self.phone.args.settle_ms) > timeout:
            delay, settled, events, reason = timeout, False, 1, "changes"
        elif mode_on(self.phone.args, "settle_loading"):
            delay, settled, events, reason = timeout, False, 0, "loading"
        elif mode_on(self.phone.args, "slow_settle"):
            # plan T11's suite_wait: a display that settles after 1200 ms.
            delay, settled, events, reason = min(1200, timeout), 1200 <= timeout, 0, None
        else:
            delay, settled, events, reason = int(self.phone.args.settle_ms), True, 0, None

        start = time.monotonic()

        def send():
            with self._ui_settling_lock:
                self._ui_settling.discard(display)
            waited = int((time.monotonic() - start) * 1000)
            body = {"ok": True, "settled": settled, "waitedMs": waited, "events": events}
            if reason is not None:
                body["reason"] = reason
            self._send_ui_settle(stream, seq, body)

        if delay > 0:
            timer = threading.Timer(delay / 1000.0, send)
            timer.daemon = True
            timer.start()
        else:
            send()

    def _send_ui_settle(self, stream, seq, body):
        reply = {"t": "ui.settle", "stream": stream}
        if seq is not None:
            reply["seq"] = seq
        reply.update(body)
        self._send(reply)

    def _on_window_resize(self, msg):
        window = self._stream_or_error(msg)
        if window is None:
            return
        delay = getattr(self.phone.args, "resize_delay_ms", 0)
        if delay > 0:
            # Hold the answer: the Mac keeps the old frame in the new window
            # shape until the timer restarts the encoder (the live-resize fill).
            # A newer resize replaces the held one.
            self.phone.events.resize_held(window.stream_id, delay)
            timer = getattr(window, "_resize_timer", None)
            if timer is not None:
                timer.cancel()
            timer = threading.Timer(delay / 1000.0, self._apply_window_resize, args=(window, msg))
            timer.daemon = True
            window._resize_timer = timer
            timer.start()
            return
        self._apply_window_resize(window, msg)

    def _apply_window_resize(self, window, msg):
        if window.stream_id not in self.windows:
            return
        before = (window.w, window.h)
        if window.mode == "phone":
            box = turn_box(msg.get("w", window.w), msg.get("h", window.h), *self.phone.screen)
            window.w, window.h = mirror_fit(*box + self.phone.screen)
        else:
            window.w = align_down(msg.get("w", window.w), window.align)
            window.h = align_down(msg.get("h", window.h), window.align)
        window.dpi = msg.get("dpi", window.dpi)
        quiet = getattr(self.phone.args, "no_resize_ack", False)
        if quiet and (window.w, window.h) == before:
            # A phone that answers a resize with nothing: the old build sends no
            # `window.resize.ack`, and a same-size dpi change only relayouts the
            # display, so no new VIDEO_CONFIG follows either.
            return
        window.start(cause="resize")
        if quiet:
            return
        # Every resize is answered (PROTOCOL.md `window.resize.ack`): the echo is
        # the request, so the Mac matches it to the one it has in flight and can
        # send the value that waited behind it.
        self._send({"t": "window.resize.ack", "stream": window.stream_id,
                    "w": msg.get("w"), "h": msg.get("h"), "dpi": msg.get("dpi"),
                    "outcome": "resized"})

    def lose_window(self, window, mac):
        """WIN-92: `window`'s app went to the Mac called `mac`. Called on that
        Mac's thread; this session's own thread says so to its Mac."""
        self.windows.pop(window.stream_id, None)

        def finish():
            window.stop()
            self.sender.forget_stream(window.stream_id)
            self.phone.events.window("moved", window.stream_id, "moved_to_computer")
            self._send({"t": "window.closed", "stream": window.stream_id,
                        "reason": "moved_to_computer", "name": mac})
            if not self.windows:
                self.audio.stop()
            self.phone.tell_the_others(self)

        self._inbound.put(("call", finish))

    def _on_window_close(self, msg):
        window = self._stream_or_error(msg)
        if window is None:
            return
        if window._resize_timer is not None:
            window._resize_timer.cancel()
            window._resize_timer = None
        window.stop()
        del self.windows[msg["stream"]]
        self.sender.forget_stream(msg["stream"])
        self._send({"t": "window.closed", "stream": msg["stream"], "reason": "requested"})
        self.phone.tell_the_others(self)
        if not self.windows:
            self.audio.stop()

    def _on_window_pause(self, msg):
        window = self._stream_or_error(msg)
        if window is not None:
            window.pause()

    def _on_stream_stats(self, msg):
        self.stats_on = bool(msg.get("on"))
        self._stats_next = time.monotonic()

    def _tick_stats(self):
        """`stream.stats`: one message per unpaused streaming window every 2 s."""
        if not self.stats_on or self.sender is None:
            return
        now = time.monotonic()
        if now < self._stats_next:
            return
        self._stats_next = now + 2.0
        for window in list(self.windows.values()):
            if not window.streaming:
                continue
            drop = 0
            episodes = 0
            if self.phone.args.stats_drop > 0 and self._stats_sent < 3:
                # The e2e's made-to-drop deltas: the first three windows carry
                # them, so a 5 s log line outside the warm-up surely sees one.
                drop = self.phone.args.stats_drop
                episodes = 1
            message = {"t": "stream.stats", "stream": window.stream_id,
                       "windowMs": 2000, "codec": window.codec,
                       "frames": window._stats_frames, "kf": window._stats_kf,
                       "kfReq": window._stats_kf_req, "bytes": window._stats_bytes,
                       "drop": drop, "dropEp": episodes, "skip": 0,
                       "targetBps": 8_000_000,
                       "encP50": 8_000, "encP95": 12_000,
                       "queueP50": 400, "queueP95": 900}
            qp = self.phone.args.stats_qp
            if qp is not None:
                message["qpP50"] = qp
                message["qpP95"] = qp
                message["qpAvg"] = float(qp)
            resends = self.phone.args.stats_retrans
            if resends > 0:
                # X0: a system-wide counter delta per message, as a phone that
                # can read /proc/net/snmp reports it.
                message["retrans"] = resends
                message["rto"] = 1
                message["lost_retrans"] = 0
            if self.phone.args.stats_no_frame and window.stream_id == 1:
                # WIN-66: one episode, open in the first two messages and then
                # its late end once; the Mac must print each line once.
                episode = {
                    "ep": 1, "ms": 1500, "phase": "draining", "display": "virtual",
                    "task": "launched", "on": "on", "keyguard": "showing",
                    "doze": "idle", "screen": "on", "nudge": 0,
                    "out": 0, "kf": 0, "bytes": 0,
                }
                if self._stats_sent < 2:
                    message["noFrame"] = episode
                elif self._stats_sent == 2:
                    episode["outcome"] = "late"
                    episode["waitedMs"] = 2600
                    message["noFrame"] = episode
            self.phone.events.tx(message)
            self._send(message)
            self._stats_sent += 1
            window._stats_frames = 0
            window._stats_bytes = 0
            window._stats_kf = 0
            window._stats_kf_req = 0

    def _on_window_resume(self, msg):
        window = self._stream_or_error(msg)
        if window is not None:
            window.start(cause="resume")

    def _on_window_keyframe(self, msg):
        window = self._stream_or_error(msg)
        if window is not None:
            window._stats_kf_req += 1
            if window._still or mode_on(self.phone.args, "still"):
                # PARAMETER_KEY_REQUEST_SYNC_FRAME applies to the encoder's
                # next input frame, and a static surface submits none: the ask
                # is counted and answered with `window.still` (PHONE-21).
                sys.stderr.write("fakephone: stream %d key request while still\n"
                                 % window.stream_id)
                return
            window.start(cause="keyframe")

    def _on_window_quality(self, msg):
        # Accepted for protocol completeness; the fake's ffmpeg pipeline keeps
        # its bitrate. The event log records it so tests can assert delivery.
        window = self._stream_or_error(msg)
        if window is None:
            return
        self.phone.events.quality(msg.get("stream", 0),
                                  msg.get("bitrate"), msg.get("maxFps"))
        sys.stderr.write("fakephone: window.quality stream=%s bitrate=%s maxFps=%s (accepted)\n"
                         % (msg.get("stream"), msg.get("bitrate"), msg.get("maxFps")))

    def _on_window_launch(self, msg):
        window = self._stream_or_error(msg)
        if window is None:
            return
        window.pkg = msg.get("pkg", window.pkg)
        window.activity = msg.get("activity", window.activity)
        window.label = window._label_for(window.pkg) or window.pkg
        window.task_title = window.label
        self._send(window.title_message())

    def _on_nav(self, msg):
        window = self._stream_or_error(msg)
        if window is None:
            return
        action = msg.get("action")
        keycode = {"back": proto.KEYCODE_BACK, "home": proto.KEYCODE_HOME,
                   "recents": proto.KEYCODE_APP_SWITCH}.get(action)
        if keycode is None:
            self._send_error("bad_request", "unknown nav action %r" % (action,), msg.get("stream"))
            return
        self.phone.events.key(msg.get("stream", 0), proto.KEY_DOWN, keycode, 0)
        self.phone.events.key(msg.get("stream", 0), proto.KEY_UP, keycode, 0)
        # --close-on-back: a back on an app's last screen ends it, so the window
        # closes with app_exited (MCP-83's wire).
        if action == "back" and mode_on(self.phone.args, "close_on_back"):
            stream_id = window.stream_id
            if window._resize_timer is not None:
                window._resize_timer.cancel()
                window._resize_timer = None
            window.stop()
            del self.windows[stream_id]
            self.sender.forget_stream(stream_id)
            self._send({"t": "window.closed", "stream": stream_id, "reason": "app_exited"})
            if not self.windows:
                self.audio.stop()

    def _on_noop(self, _msg):
        return

    def _on_audio_start(self, msg):
        codecs = msg.get("codecs") or []
        if self.CODEC_CHOICE(codecs) is None:
            return
        # The Mac may send audio.start in the same batch as window.open (the
        # shared-app open command does), so the window can still be in flight;
        # the capture follows it. The real phone's AudioCapture tolerates the
        # same ordering by starting on the next window change.
        self.audio.start()
        self._send({"t": "audio.state", "on": True, "codec": AudioTone.CODEC})

    def _on_audio_stop(self, _msg):
        self.audio.stop()
        self._send({"t": "audio.state", "on": False, "codec": 0})

    @staticmethod
    def CODEC_CHOICE(codecs):
        try:
            offered = [int(c) for c in codecs]
        except (TypeError, ValueError):
            return None
        if AudioTone.CODEC in offered:
            return AudioTone.CODEC
        return None


# --- mDNS registration -----------------------------------------------------
class MDNS(object):
    def __init__(self, name, port, device_id):
        self.name = name
        self.port = port
        self.device_id = device_id
        self.proc = None

    def start(self):
        cmd = [DNS_SD, "-R", self.name, SERVICE_TYPE, "local", str(self.port),
               "v=1", "id=" + self.device_id, "name=" + self.name, "model=" + DEVICE_MODEL]
        self.proc = subprocess.Popen(cmd, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)

    def stop(self):
        proc = self.proc
        self.proc = None
        if proc is None:
            return
        try:
            proc.terminate()
            proc.wait(timeout=5)
        except Exception:
            try:
                proc.kill()
            except OSError:
                pass


# --- the phone -------------------------------------------------------------
class FakePhone(object):
    def clock_us(self):
        """The phone's one monotonic clock, in microseconds: VIDEO_FRAME pts and
        pong.now are on it (the real phone uses CLOCK_MONOTONIC)."""
        return int(time.monotonic() * 1_000_000)

    def __init__(self, args):
        self.args = args
        self.name = args.name
        # WIN-44/WIN-46: the synthetic tasks the fake has opened or reported,
        # and the one-shot report scheduled by --report-task-after.
        self.known_tasks = set()
        self.report_task_done = False
        # The screen as it is turned now (the phone mirror follows it).
        self.screen = (SCREEN_W, SCREEN_H)
        # Display 0's power state (`state.screen`); --screen-off starts dark.
        self.screen_state = "off" if getattr(args, "screen_off", False) else "on"
        # `state.battery`/`state.charging`; the ctl file's `battery` line moves them.
        self.battery = BATTERY
        self.charging = False
        # `state.locked`: the fake is locked unless --unlocked (PANEL-30 reads
        # the browser's page only while the phone is unlocked).
        self.locked = not getattr(args, "unlocked", False)
        # SET-DEV-27: the phone's own "read the browser's page" switch, off
        # unless --page-reading; page.enable changes it.
        self.page_reading = bool(getattr(args, "page_reading", False))
        # `state.panel`: "off" while the Mac holds the mirrored panel off.
        self.panel_state = "on"
        # None until --secure-after puts a secure surface over display 0.
        self.secure_state = None
        # `state.lockSource`: which source reported the locked value.
        self.lock_source = args.lock_source
        # --drop-after drops the first session once; later ones stay up.
        self.dropped_once = False
        # How many app lists the Mac has asked for: --apps-revise answers the
        # second and later ones with the installed/uninstalled changes.
        self.apps_list_count = 0
        # --dnd-person-after is one person change, not one per session.
        self.person_dnd_done = False
        # The two app switches, mutable through the ctl file so a check can
        # replay the person's off/on sequence (Session.kt reads them per hello).
        self.refuse_connections = args.refuse_connections
        self.refuse_pairings = args.refuse_pairings
        # What setup still needs; None once the shell service serves.
        self.setup_needs = args.setup
        # The real phone's post-deny window: `--deny N` refuses the next N
        # prompts, and each refusal opens the same 30 s `pair_cooldown`.
        self.deny_remaining = args.deny
        self.cooldown_window = args.pair_cooldown_window
        self.pair_cooldown_until = (time.time() + self.cooldown_window
                                    if args.pair_cooldown else 0.0)
        tls_guard()
        self.store = Store(args.state)
        if args.forget_macs and self.store.clients:
            # The phone's Forget All: the pins go, the identity and id stay.
            self.store.clients = {}
            self.store.save()
        # One identity per state file's directory, so restarts keep serving the
        # same cert the Mac pins; `--tls-identity` overrides (the rotated-cert
        # case points at a different dir).
        self.tls_identity_dir = args.tls_identity or (args.state + ".identity")
        self.fp_hex = None
        if not args.no_tls:
            self.fp_hex = make_identity(self.tls_identity_dir)
        self.events = EventLog(args.events)
        # A zero line first: a check that reads before anything happened still
        # sees both counters.
        self.events.emit_counters()
        # DND (docs/design/focus.md): --dnd-unsupported acts like an old build
        # (no state.dnd, phone.dnd is an unknown message); --dnd-person starts
        # in a mode the person set, which the restore rule must leave alone.
        self.zen = FakeZen(person=args.dnd_person, supported=not args.dnd_unsupported)
        # Now Playing (v0.2 #9): the two fake sessions, their position and volume.
        self.media = FakeMedia()
        self.fake_ringer = FakeRinger(supported=not args.ringer_unsupported)
        self.fake_hotspot = FakeHotspot(supported=not args.hotspot_unsupported,
                                        fails=args.hotspot_fails)
        # Music volume (docs/PROTOCOL.md "Volume"): --volume-unsupported acts
        # like a build that cannot read STREAM_MUSIC (no state fields, unknown
        # phone.volume).
        self.fake_volume = FakeVolume(args.volume, args.volume_max,
                                      supported=not args.volume_unsupported)
        # The fake /sdcard (docs/design/files.md §6): the e2e check builds a
        # tree here and the fs.* handlers serve it with the phone's rules.
        self.fs = FsFake(args.fs_root) if args.fs_root else None
        self.sender = None            # the newest session's sender
        # The Macs on the phone (PAIR-43): every session that holds a place, in
        # the order they came, and the one that is still pairing (PAIR-45).
        self._sessions = []
        self._pairing = None
        self._slot_lock = threading.Lock()
        self._stop = threading.Event()
        self._srvs = []
        self._srv = None
        self._icon_cache = {}
        self._layers_cache = {}
        self._icon_lock = threading.Lock()
        self._display_seq = 100
        # Task ids are the phone's own (WIN-25): they name a display's task and
        # are not stable across a reconnect.
        self._task_seq = 0
        self._display_lock = threading.Lock()
        self._mdns = None
        self._ctl_mtime = None
        self._ctl_thread = None
        self.label_dir = tempfile.mkdtemp(prefix="fakephone-") if args.labels else None
        # The encoder's own limits (ISS-39): an app stream is aligned to
        # `encoder_align` and the Mac is told so in `welcome` when
        # `--encoder-report` is on. The defaults are the old phone's: 16 px and
        # no report.
        self.encoder_align = max(1, int(args.encoder_align))
        self.encoder_max_w, self.encoder_max_h = args.encoder_max
        self.encoder_pixels = int(args.encoder_pixels)
        self.crisp_dir = args.crisp_pattern
        if self.crisp_dir:
            os.makedirs(self.crisp_dir, exist_ok=True)
        self._crisp_cache = set()
        # Drops that finished, so bytes arriving after the result (a re-sent
        # tail) are reported like the real receiver's "more bytes than announced".
        self._finished_drops = {}

    def custom_tab(self):
        """`--custom-tab` (or the mode file's `custom-tab` word): a browser's
        Custom Tab is on top of the front app's task and every app window's
        (#443, PANEL-30, WIN-84)."""
        return mode_on(self.args, "custom_tab")

    def browser_pkgs(self):
        """The packages `--browser-pkg` lists with `browser: true` (WIN-84)."""
        return set(getattr(self.args, "browser_pkg", None) or [])

    @property
    def _session(self):
        """The Mac that came last: what the ctl file and the switches act on."""
        with self._slot_lock:
            return self._sessions[-1] if self._sessions else self._pairing

    def other_sessions(self, session):
        """The other Macs that have had their welcome."""
        with self._slot_lock:
            return [s for s in self._sessions if s is not session and s._welcomed and not s._ending]

    def mac_name(self, session):
        """The Mac's paired name; of two with one name the later one is
        numbered (PAIR-46)."""
        name = (self.store.clients.get(session.client_id) or {}).get("name") or session.client_name or "Mac"
        same = [cid for cid, entry in list(self.store.clients.items()) if entry.get("name") == name]
        place = same.index(session.client_id) if session.client_id in same else 0
        return name if place == 0 else "%s %d" % (name, place + 1)

    def others_of(self, session):
        """`state.others` for one Mac (PAIR-46)."""
        return [{"name": self.mac_name(other),
                 "windows": len([w for w in list(other.windows.values()) if w.mode == "app"])}
                for other in self.other_sessions(session)]

    def tell_the_others(self, session):
        """A Mac came, left, or changed its windows: the others hear it."""
        for other in self.other_sessions(session):
            if other.sender is not None:
                other.send_state()

    def app_window_count(self):
        """Every Mac's app windows: the cap is the phone's (WIN-32)."""
        with self._slot_lock:
            sessions = list(self._sessions)
        return len([w for s in sessions for w in list(s.windows.values()) if w.mode == "app"])

    def window_elsewhere(self, session, pkg):
        """The other Mac's window that holds `pkg`'s one task, or None. An app
        that runs twice, and a link's target, are never taken (WIN-92)."""
        if not pkg or pkg == "link" or any(a["pkg"] == pkg and a.get("multi") for a in APPS):
            return None
        for other in self.other_sessions(session):
            for window in list(other.windows.values()):
                if window.mode == "app" and window.pkg == pkg:
                    return window
        return None

    def take_place(self, session):
        """A Mac that just paired takes one of the places, or finds them full."""
        with self._slot_lock:
            if self._pairing is session:
                self._pairing = None
            if len(self._sessions) >= self.args.max_macs:
                return False
            self._sessions.append(session)
            return True

    def mac_codecs(self, session=None):
        """The codecs the session's hello said that Mac decodes (the newest
        Mac's, without one). A hello without the list is an older Mac: AVC only."""
        hello = getattr(session or self._session, "hello", None) or {}
        offered = hello.get("codecs")
        if not isinstance(offered, list):
            return ["avc"]
        return [name for name in offered if name in ("avc", "hevc")] or ["avc"]

    def stream_codec(self, session=None):
        """`--codec hevc` runs only when the Mac listed HEVC, as the real phone
        does; otherwise the one fallback line names the Mac."""
        if self.args.codec != "hevc":
            return "avc"
        if "hevc" not in (self.mac_codecs() if session is None else self.mac_codecs(session)):
            sys.stderr.write("fakephone: codec=hevc unsupported: mac\n")
            return "avc"
        return "hevc"

    def accept_tls(self, raw):
        """One TLS 1.3 handshake per connection (the SSLContext is per
        connection, so the captured client cert only ever belongs to it)."""
        cert_path, key_path = identity_paths(self.tls_identity_dir)
        return proto.tls_server_session(cert_path, key_path, raw)

    def crisp_assets(self, width, height):
        """The pattern PNG fed to the encoder and its region map (ISS-39).

        Written once per stream size; the check measures the Mac's drawn pixels
        against the PNG, which is the encoder's exact source.
        """
        png = os.path.join(self.crisp_dir, "pattern-%dx%d.png" % (width, height))
        if png not in self._crisp_cache:
            data, regions = render_crisp_png(width, height)
            with open(png, "wb") as fp:
                fp.write(data)
            with open(png[:-4] + ".json", "w") as fp:
                json.dump({"w": width, "h": height,
                           "regions": {name: list(rect) for name, rect in regions.items()}}, fp)
            self._crisp_cache.add(png)
        return png

    def next_display_id(self):
        with self._display_lock:
            self._display_seq += 1
            return self._display_seq

    def next_task_id(self):
        """A task id per open window (`window.opened`'s `taskId`, WIN-25): the
        phone's own id for the display's task."""
        with self._display_lock:
            self._task_seq += 1
            return 1000 + self._task_seq

    def task_exists(self, task_id):
        return task_id in self.known_tasks

    # The sizes the Mac may ask for (`apps.icon`'s optional px): the phone
    # clamps to what a launcher draws, exactly like the real one.
    @staticmethod
    def layer_size(px):
        if px is None:
            return 216
        return max(216, min(1296, int(px)))

    def flat_size(self, px):
        return 96 if px is None else self.layer_size(px) * 2 // 3

    def icon_png(self, pkg, px=None):
        if pkg in NO_ICON_PKGS:
            return b""
        size = self.flat_size(px)
        key = (pkg, size)
        with self._icon_lock:
            cached = self._icon_cache.get(key)
            if cached is not None:
                return cached
        if pkg == COVER_FLAT_PKG:
            png = render_cover_flat_png(size, COVER_FLAT_RGB)
        elif pkg == PLATE_FLAT_PKG:
            png = render_plate_flat_png(size, PLATE_FLAT_RGB)
        else:
            png = render_text_png(self._icon_letter(pkg) or "?", size, size, (255, 255, 255), pkg_color(pkg))
        with self._icon_lock:
            self._icon_cache[key] = png
        return png

    def icon_layers(self, pkg, px=None):
        """fg/bg of the adaptive icons (base64), like the real phone's `icon`
        message fields, rendered at the asked size; None for a flat icon or one
        without an icon at all. The pattern is a white bg layer and a blue disc
        fg layer, so a rendered icon's centre colour says which one is on top."""
        if pkg in NO_ICON_PKGS or not is_adaptive_pkg(pkg):
            return None
        size = self.layer_size(px)
        key = (pkg, size)
        with self._icon_lock:
            cached = self._layers_cache.get(key)
        if cached is not None:
            return cached
        fg = render_disc_png(size, (51, 144, 236, 255))
        bg = _png(size, size, [bytearray(b"\xff\xff\xff" * size) for _ in range(size)])
        layers = {"fg": base64.b64encode(fg).decode("ascii"),
                  "bg": base64.b64encode(bg).decode("ascii"),
                  "px": size}
        with self._icon_lock:
            self._layers_cache[key] = layers
        return layers

    def _icon_letter(self, pkg):
        for app in APPS:
            if app["pkg"] == pkg:
                return app["label"][:1]
        return (pkg.rsplit(".", 1)[-1] or "?")[:1]

    def report_code(self, code):
        try:
            print("Pairing code: %s" % code)
            sys.stdout.flush()
        except (IOError, OSError):
            pass

    def ask_allow(self, name):
        try:
            ans = input("Allow %r to pair? [y/N]: " % name)
        except EOFError:
            return False
        return ans.strip().lower() in ("y", "yes")

    # called from the sender thread when a stalled stream caught up
    def on_backlog_cleared(self, session, stream_id):
        # --no-backlog-restart: the stats rig needs a steady encoder; a real
        # phone never rebuilds its encoder for a cleared socket queue.
        if self.args.no_backlog_restart:
            return
        window = session.windows.get(stream_id)
        if window is not None:
            threading.Thread(target=window.start, args=(False, "backlog"),
                             daemon=True).start()

    def _reject_busy(self, conn):
        try:
            if not self.args.no_tls:
                try:
                    conn = self.accept_tls(conn)
                except Exception as exc:
                    dbg("busy tls wrap failed: %s: %s" % (type(exc).__name__, exc))
                    try:
                        conn.close()
                    except OSError:
                        pass
                    return
            conn.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
            conn.sendall(proto.pack_json({"t": "error", "code": "busy",
                                          "message": "another session is active"}))
            try:
                conn.shutdown(socket.SHUT_WR)
            except OSError:
                pass
            conn.settimeout(2.0)
            try:
                while conn.recv(4096):
                    pass
            except OSError:
                pass
        finally:
            try:
                conn.close()
            except OSError:
                pass

    def run(self):
        ports = []
        first_port = None
        for index in range(max(1, self.args.paths)):
            srv = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
            srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
            if index == 0:
                srv.bind(("0.0.0.0", self.args.port))
            else:
                want = (first_port + index) if first_port else 0
                try:
                    srv.bind(("0.0.0.0", want))
                except OSError as exc:
                    srv.close()
                    raise SystemExit("fakephone: path listener %d cannot bind port %d: %s"
                                     % (index + 1, want, exc))
            port = srv.getsockname()[1]
            if first_port is None:
                first_port = port
            srv.listen(8)
            srv.settimeout(0.5)
            ports.append(port)
            self._srvs.append(srv)
            print("fakephone %s listening on 0.0.0.0:%d (path %d/%d)"
                  % (self.store.device_id, port, index + 1, max(1, self.args.paths)),
                  file=sys.stderr)
        self._srv = self._srvs[0]
        self.events.paths(ports)
        if self.args.no_resize_ack:
            print("fakephone: window.resize acks off (an old build)", file=sys.stderr)
        if not self.args.no_mdns:
            self._mdns = MDNS(self.name, ports[0], self.store.device_id)
            try:
                self._mdns.start()
                print("fakephone advertising %s as %r" % (SERVICE_TYPE, self.name),
                      file=sys.stderr)
            except OSError as exc:
                sys.stderr.write("fakephone: mDNS unavailable (%s)\n" % exc)
                self._mdns = None

        for srv in self._srvs:
            threading.Thread(target=self._accept_loop, args=(srv,), daemon=True).start()
        if self.args.ctl_file:
            self._ctl_thread = threading.Thread(target=self._watch_ctl, daemon=True)
            self._ctl_thread.start()
        while not self._stop.wait(0.5):
            pass
        self.shutdown()

    def _watch_ctl(self):
        """--ctl-file: run-time changes so a check can break a path once it has
        read the Mac's random path id from the hello event."""
        while not self._stop.wait(0.05):
            try:
                mtime = os.stat(self.args.ctl_file).st_mtime
            except OSError:
                continue
            if mtime == self._ctl_mtime:
                continue
            self._ctl_mtime = mtime
            try:
                with open(self.args.ctl_file) as fp:
                    lines = [line.strip() for line in fp if line.strip()]
            except OSError:
                continue
            if not lines:
                continue
            self.events.path("ctl", None, current=None, line=lines[-1])
            self._run_ctl(lines[-1])

    def _run_ctl(self, line):
        parts = line.split()
        if not parts:
            return
        command = parts[0]
        # The two app switches work with no live session (the person's own
        # settings): a check can replay Allow connections off and on between
        # pairing attempts, as the person did.
        if command == "connections" and len(parts) >= 2:
            self.refuse_connections = parts[1] == "off"
            return
        if command == "pairings" and len(parts) >= 2:
            self.refuse_pairings = parts[1] == "off"
            return
        if command == "setup" and len(parts) >= 2:
            self.setup_needs = None if parts[1] == "done" else parts[1]
            return
        if command == "battery" and len(parts) >= 2:
            # `battery LEVEL [charging]`: the next `state`, sent now when a Mac
            # is connected (NOTIFY-26).
            try:
                self.battery = int(parts[1])
            except ValueError:
                return
            self.charging = parts[2:] == ["charging"]
            session = self._session
            if session is not None and session.sender is not None:
                session.send_state()
            return
        if command == "deny" and len(parts) >= 2:
            try:
                self.deny_remaining = max(0, int(parts[1]))
            except ValueError:
                pass
            return
        if command == "cooldown" and len(parts) >= 2:
            # The check's seam for the phone's post-deny window: `cooldown N`
            # re-arms it for N s, `cooldown end` closes it early. The Mac's own
            # 30 s deadline never changes (R2).
            if parts[1] == "end":
                self.pair_cooldown_until = 0.0
            else:
                try:
                    self.pair_cooldown_until = time.time() + float(parts[1])
                except ValueError:
                    pass
            return
        if command == "end" and len(parts) >= 2:
            # One Mac's whole session ends, as when its 30 s without a path are
            # over; it then comes back with a new one (WIN-94).
            name = " ".join(parts[1:])
            with self._slot_lock:
                named = list(self._sessions)
            for mac in named:
                if self.mac_name(mac) == name:
                    mac.close()
            return
        session = self._session
        if session is None or session.hub is None:
            return
        if command in ("pong", "slow") and len(parts) >= 3:
            selector = parts[1]
            mode = parts[2]
            targets = self._live_path_ids(session)
            for path_id in targets:
                index = self._path_index(session, path_id)
                if not session._path_selector_matches(selector, path_id, index):
                    continue
                if command == "slow":
                    try:
                        delay = float(mode)
                    except ValueError:
                        delay = 0.0
                    session.hub.set_pong_mode(path_id, delay)
                elif mode == "off":
                    session.hub.set_pong_mode(path_id, True)
                elif mode == "on":
                    session.hub.set_pong_mode(path_id, 0)
                elif mode == "delay":
                    ms = int(parts[3]) if len(parts) > 3 else 300
                    session.hub.set_pong_mode(path_id, ms)
        elif command == "drop" and len(parts) >= 2:
            selector = parts[1]
            for path_id in self._live_path_ids(session):
                index = self._path_index(session, path_id)
                if session._path_selector_matches(selector, path_id, index):
                    session._inbound.put(("drop", path_id))
        elif command == "forget":
            self.forget_live_session()

    def forget_live_session(self):
        """PAIR-30: the person forgets this Mac while its session is live. Send
        the authenticated `forgotten` on it, let the writer drain, then close and
        drop every pin (a Forget All keeps the identity and id)."""
        session = self._session
        if session is None or session.hub is None:
            return False
        # The phone's live-session errors carry `stream: 0` for a session-level
        # error (Session.sendError in the app); the fake matches that wire shape.
        session._send_error("forgotten", "the person forgot this Mac", 0)
        # The frame rides the path writer; give it the same drain the phone's
        # teardown gives a refusal before the socket goes.
        time.sleep(0.3)
        session.close()
        self.store.clients = {}
        self.store.save()
        self.events.session("forgotten")
        return True

    @staticmethod
    def _live_path_ids(session):
        return list(session._path_conns.keys())

    @staticmethod
    def _path_index(session, path_id):
        for index, pid in enumerate(session._path_conns.keys(), start=1):
            if pid == path_id:
                return index
        return 0

    def _accept_loop(self, srv):
        while not self._stop.is_set():
            try:
                conn, addr = srv.accept()
            except socket.timeout:
                continue
            except OSError:
                return
            port = srv.getsockname()[1]
            threading.Thread(target=self.handle_connection, args=(conn, addr, port),
                             daemon=True).start()

    def _is_pinned(self, client_id, mac_fp):
        pinned = self.store.pinned_for(client_id)
        return pinned is not None and hmac.compare_digest(pinned, mac_fp)

    def _admit(self, msg, mac_fp, conn):
        """Who gets in (docs/specs/pairing.md, PAIR-43, PAIR-45), the slot lock
        held: `(decision, the same Mac's drained session or None)`."""
        join = msg.get("join")
        client = msg.get("clientId")
        busy = ("busy", "busy", "one session at a time")
        if join:
            live = next((s for s in self._sessions if s.session_id == join), None)
            # Another Mac's id is no session of this one (PATH-11).
            if live is None or live.client_id != client:
                return ("error", "no_session", None), None
            if not live._welcomed:
                return busy, None
            if self.args.no_rejoin and live._grace_deadline is not None:
                # The phone has no route back either: its own grace is running,
                # so a join gets no answer at all and the connection closes
                # (pathgrace waits the Mac's whole 30 s grace; a `busy` reply
                # would end it at once, RR-12).
                return ("silent",), None
            pinned = self.store.pinned_for(client)
            if pinned is not None and not hmac.compare_digest(pinned, mac_fp):
                return ("error", "bad_pin", None), None
            result = live.attach_conn(conn, msg)
            if result == "attached":
                return ("attached",), None
            if result == "too_many":
                return ("error", "too_many_paths", None), None
            return busy, None
        own = next((s for s in self._sessions if s.client_id == client), None)
        if own is not None:
            # No path is left (the session is in its grace) and this is its own
            # pinned Mac: adopt the new connection, waiting at most 2 s for the
            # old teardown (docs/PROTOCOL.md §4). A live one keeps its slot here
            # and answers busy.
            pinned = self.store.pinned_for(client)
            same_mac = pinned is None or hmac.compare_digest(pinned, mac_fp)
            drained = own.hub is None or own.hub.path_count == 0
            if own._welcomed and same_mac and drained:
                return ("founder",), own
            return busy, None
        if len(self._sessions) >= self.args.max_macs:
            return ("error", "full", "already connected to %d Macs" % self.args.max_macs), None
        if self._pairing is not None and not self._is_pinned(client, mac_fp):
            return ("busy", "busy", "another Mac is pairing"), None
        return ("founder",), None

    def _refuse_conn(self, conn, code, message=None, **fields):
        try:
            obj = dict({"t": "error", "code": code}, **fields)
            if message:
                obj["message"] = message
            conn.sendall(proto.pack_json(obj))
            try:
                conn.shutdown(socket.SHUT_WR)
            except OSError:
                pass
            conn.settimeout(2.0)
            try:
                while conn.recv(4096):
                    pass
            except OSError:
                pass
        finally:
            try:
                conn.close()
            except OSError:
                pass

    def handle_connection(self, conn, addr, listener_port=None):
        """TLS, hello, then the session slot (docs/PROTOCOL.md §4).

        Only this method reads the hello: it decides a new session, a join or
        a refusal before the session thread exists."""
        handed_off = False
        try:
            # The real phone's socket setup runs on the raw accepted socket,
            # before TLS (Server.serve): a slow link then backs up in the app's
            # own send queue instead of the kernel's megabytes.
            lowat = configure_socket(conn)
            dbg("notsent lowat %s" % ("on" if lowat == 0 else "failed errno=%d" % lowat))
            if not self.args.no_tls:
                conn = self.accept_tls(conn)
            self.events.session("open")
            reader = proto.FrameReader()
            try:
                frame = proto.recv_frame(conn)
            except socket.timeout:
                dbg("hello read timed out")
                return
            if frame is None:
                return
            if frame.type != proto.TYPE_JSON:
                self._refuse_conn(conn, "protocol", "expected hello")
                return
            msg = proto.unpack_json(frame)
            self.events.rx(msg)
            if msg.get("t") != "hello":
                self._refuse_conn(conn, "protocol", "expected hello")
                return
            if not self.args.legacy_phone:
                if msg.get("v") != self.args.version:
                    # PATH-1: the answer names the version that refused. Log
                    # the decision before the write-and-drain, so a check never
                    # waits on how long the peer takes to close.
                    self.events.path("version_refused", None,
                                     current=None, peer=msg.get("v"), v=self.args.version)
                    self._refuse_conn_version(conn, self.args.version)
                    return
            self.events.hello(msg, listener=listener_port)
            mac_fp = (proto.point_fp_from_der(conn.client_der)
                      if getattr(conn, "client_der", None) else "")
            decision = ("founder",)
            stale = None
            with self._slot_lock:
                decision, stale = self._admit(msg, mac_fp, conn)
                if decision[0] == "founder":
                    session = Session(self, conn, addr, self.session_ended)
                    session.hello = msg
                    session.client_id = msg.get("clientId")
                    # --join fixes the served id so a second fake can be told it.
                    session.session_id = self.args.join or os.urandom(16).hex()
                    path_id = msg.get("path")
                    if not isinstance(path_id, str) or not path_id:
                        path_id = paths_random_id(set())
                    session.path_id = path_id
                    if stale is not None:
                        self._sessions.remove(stale)
                    if self._is_pinned(msg.get("clientId"), mac_fp) or self.args.legacy_phone:
                        self._sessions.append(session)
                    else:
                        self._pairing = session
            if decision[0] == "attached":
                handed_off = True
                return
            if decision[0] == "silent":
                return
            if decision[0] in ("busy", "error"):
                fields = {"max": self.args.max_macs} if decision[1] == "full" else {}
                if decision[1] == "full":
                    self.events.session("refused_full")
                self._refuse_conn(conn, decision[1], decision[2] if len(decision) > 2 else None, **fields)
                return
            if stale is not None:
                stale.close()
                stale._end_session()
                stale._ended.wait(2.0)
            handed_off = True
            session.start()
        except proto.ProtocolError as exc:
            dbg("connection protocol error: %s" % exc)
        except Exception as exc:
            dbg("connection dropped: %s: %s" % (type(exc).__name__, exc))
        finally:
            if not handed_off:
                try:
                    conn.close()
                except OSError:
                    pass

    def _refuse_conn_version(self, conn, own):
        try:
            conn.sendall(proto.pack_json({"t": "error", "code": "version", "v": own}))
            try:
                conn.shutdown(socket.SHUT_WR)
            except OSError:
                pass
            conn.settimeout(2.0)
            try:
                while conn.recv(4096):
                    pass
            except OSError:
                pass
        finally:
            try:
                conn.close()
            except OSError:
                pass

    def session_welcomed(self, session):
        self.tell_the_others(session)

    def session_ended(self, session):
        with self._slot_lock:
            if self._pairing is session:
                self._pairing = None
            if session in self._sessions:
                self._sessions.remove(session)
        self.tell_the_others(session)

    def shutdown(self):
        self._stop.set()
        for srv in self._srvs:
            try:
                srv.close()
            except OSError:
                pass
        self._srvs = []
        self._srv = None
        if self._mdns is not None:
            self._mdns.stop()
            self._mdns = None
        with self._slot_lock:
            sessions = self._sessions + ([self._pairing] if self._pairing is not None else [])
        for session in sessions:
            session.close()
        for session in sessions:
            session._thread.join(timeout=5)
        self.events.close()
        if self.label_dir:
            shutil.rmtree(self.label_dir, ignore_errors=True)


def size_arg(raw):
    """`WxH` on the command line."""
    parts = str(raw).lower().split("x")
    if len(parts) != 2 or not all(part.isdigit() for part in parts):
        raise argparse.ArgumentTypeError("want WxH, got %r" % raw)
    return int(parts[0]), int(parts[1])


def build_parser():
    p = argparse.ArgumentParser(description="Fake Contigua phone (protocol-faithful).")
    p.add_argument("--port", type=int, default=0, help="TCP port (0 = ephemeral)")
    p.add_argument("--version", type=int, default=paths.CURRENT_VERSION, metavar="N",
                   help="protocol version in hello/welcome (default 4; 3 is the old peer)")
    p.add_argument("--paths", type=int, default=1, metavar="N",
                   help="how many path listeners to open (ports PORT..PORT+N-1)")
    p.add_argument("--join", metavar="ID", default=None,
                   help="serve only this 32-hex session id (a founder uses it as its id)")
    p.add_argument("--ping-on-welcome", action="store_true",
                   help="ping each path the moment its welcome is written (the real server does)")
    p.add_argument("--no-pong", metavar="PATH", action="append", default=[],
                   help="black-hole a path's pings (PATH = id, join index, or 'all')")
    p.add_argument("--slow-pong", nargs=2, metavar=("PATH", "MS"), action="append", default=[],
                   help="delay a path's pong by MS (scores it worse without failing it)")
    p.add_argument("--drop-path", nargs=3, metavar=("PATH", "AFTER", "SECONDS"),
                   action="append", default=[],
                   help="close a path SECONDS after start (PATH = id, join index, or 'all')")
    p.add_argument("--no-rejoin", action="store_true",
                   help="answer a join busy while the session waits for a path "
                        "(a phone whose route is gone, for the Mac's 30 s grace check)")
    p.add_argument("--ctl-file", metavar="PATH", default=None,
                   help="change a live path at run time: `pong ID on|off|delay [MS]`, "
                        "`slow ID MS`, `drop ID` (ID = path id, join index, or 'all'), "
                        "`battery LEVEL [charging]` (NOTIFY-26), "
                        "`end NAME` (that Mac's session is over, #558), "
                        "or `forget` (PAIR-30: tell the live Mac it was forgotten, then close)")
    p.add_argument("--name", default="FakePhone", help="device name advertised over mDNS")
    p.add_argument("--no-mdns", action="store_true", help="do not advertise over mDNS")
    p.add_argument("--refuse-connections", action="store_true",
                   help="refuse every Mac at the handshake (the phone's Allow connections switch is off)")
    p.add_argument("--forget-macs", action="store_true",
                   help="forget every pinned Mac at start (the phone's Forget All); "
                        "the identity and the device id stay")
    p.add_argument("--refuse-pairings", action="store_true",
                   help="refuse unknown Macs at the handshake (the phone's Allow new pairings switch is off)")
    p.add_argument("--setup", metavar="NEEDS", default=None,
                   help="answer `setup` with this token instead of `welcome`, like a phone whose "
                        "shell service is not running; the ctl file changes it (`setup TOKEN`) "
                        "or ends it (`setup done`)")
    p.add_argument("--auto-allow", action="store_true",
                   help="accept pairing requests without the terminal y/n prompt")
    p.add_argument("--allow-delay", type=float, default=0.0, metavar="SECONDS",
                   help="with --auto-allow, wait this long before tapping Allow (a person comparing codes)")
    p.add_argument("--state", default=DEFAULT_STATE, metavar="PATH",
                   help="paired-client state file (default: %(default)s)")
    p.add_argument("--events", metavar="PATH", help="write JSON Lines session events here")
    p.add_argument("--no-labels", dest="labels", action="store_false",
                   help="do not overlay the stream id/size label")
    p.add_argument("--text-frame", metavar="WORD", default=None,
                   help="draw WORD large on a white band in every app stream "
                        "(a stable frame for the Live Text check)")
    p.add_argument("--image-frame", metavar="PATH", default=None,
                   help="encode this still picture in every stream, cover-cropped "
                        "to the stream's size and with no label (a fixture)")
    p.add_argument("--codec", choices=("avc", "hevc"), default="avc", metavar="CODEC",
                   help="encode HEVC for the bench's C1 arm; it falls back to H.264 when "
                        "the Mac's hello.codecs does not list hevc")
    p.add_argument("--encoder-align", type=int, default=2, metavar="N",
                   help="an app stream's size alignment (the encoder's own; default 2)")
    p.add_argument("--encoder-max", type=size_arg, default=(2560, 2560), metavar="WxH",
                   help="the encoder's maximum frame (default 2560x2560, the same cap "
                        "the old Mac rule used)")
    p.add_argument("--encoder-pixels", type=int, default=4_096_000, metavar="N",
                   help="the encoder's largest pixel count at 60 fps (default 4096000)")
    p.add_argument("--encoder-report", dest="encoder_report", action="store_true", default=True,
                   help="report the encoder's limits in welcome.device.encoder (ISS-39); on by default")
    p.add_argument("--no-encoder-report", dest="encoder_report", action="store_false",
                   help="emulate a phone that predates the encoder report (the Mac's old "
                        "16 px / 2560 px rule)")
    p.add_argument("--crisp-pattern", metavar="DIR", default=None,
                   help="app streams draw a still 1 px-line and small-text pattern, and DIR "
                        "gets the lossless source PNG + region map (ISS-39's crispness metric)")
    p.add_argument("--pad", action="store_true",
                   help="the phone mirror's frames carry a black band at the right and bottom; "
                        "window.content says where the picture is (the Mac must crop it)")
    p.add_argument("--frame-events", action="store_true",
                   help="log each stream's cumulative frame count once a second")
    p.add_argument("--video-sizes", metavar="KEY:DMIN:DMAX", default=None,
                   help="pad each access unit to KEY bytes (keyframes) or a random "
                        "DMIN..DMAX bytes (deltas), the audiogap wire-load pattern")
    p.add_argument("--frame-gap-after", type=float, default=0.0, metavar="SECONDS",
                   help="hold delivered frames once, this long after a stream's first frame")
    p.add_argument("--frame-gap-ms", type=int, default=0, metavar="MS",
                   help="with --frame-gap-after, the held gap in milliseconds")
    p.add_argument("--stats-drop", type=int, default=0, metavar="N",
                   help="report N deltas dropped in the first stream.stats message (an old queue)")
    p.add_argument("--stats-qp", type=int, default=None, metavar="QP",
                   help="report this average QP in every stream.stats (a codec with encoding statistics)")
    p.add_argument("--stats-retrans", type=int, default=0, metavar="N",
                   help="report N TCP resends per stream.stats window (plus one timeout), "
                        "as the phone's system-wide counters would")
    p.add_argument("--stats-no-frame", action="store_true",
                   help="carry one WIN-66 no-frame episode: open in the first two stats "
                        "messages, then its late end once")
    p.add_argument("--no-backlog-restart", action="store_true",
                   help="do not restart a stream's encoder when the sender's backlog clears "
                        "(a steady stream for the stats check)")
    p.add_argument("--demo-apps", type=int, default=0, metavar="N",
                   help="pad the app list to N apps (grid screenshots)")
    p.add_argument("--apps-revise", action="store_true",
                   help="answer the second and later apps.list with the installed/uninstalled "
                        "changes from --apps-drop/--apps-add (the Mac reconciles on reconnect)")
    p.add_argument("--apps-drop", action="append", default=[], metavar="PKG",
                   help="with --apps-revise, an app uninstalled before the next list")
    p.add_argument("--apps-add", action="append", default=[], metavar="PKG=LABEL",
                   help="with --apps-revise, an app installed before the next list")
    p.add_argument("--no-icon-every", type=int, default=0, metavar="K",
                   help="with --demo-apps, every K-th app has no icon")
    p.add_argument("--dup-launcher", action="store_true",
                   help="send a second launcher activity for com.android.settings: two entries, one package")
    p.add_argument("--no-label-app", metavar="PKG", default=None,
                   help="send that package's entry with an empty label (a broken package)")
    p.add_argument("--first-frame-delay", type=float, default=0.0, metavar="SECONDS",
                   help="hold a window's first config/frame this long after window.open "
                        "(the Mac's opening cover: loading, then the first frame)")
    p.add_argument("--screen-off-after", type=float, default=0.0, metavar="SECONDS",
                   help="after the phone window opens, the panel times out: send state.screen off and stop frames")
    p.add_argument("--panel-ends-after", type=float, default=0.0, metavar="SECONDS",
                   help="after phone.panel off, the person's power button ends it this long "
                        "later: send state.panel on and resume the mirror")
    p.add_argument("--panel-delay-ms", type=int, default=0, metavar="MS",
                   help="send the phone.panel reply's state.panel this many ms late: the "
                        "phone's own report latency (a real phone's blocking panel write)")
    p.add_argument("--panel-refuse", action="store_true",
                   help="answer every phone.panel with error unavailable (a build that "
                        "cannot control its panel): the Mac must say the request failed")
    p.add_argument("--dnd-person-after", type=float, default=0.0, metavar="SECONDS",
                   help="after a Mac phone.dnd leaves DND on, the person turns it off "
                        "on the phone this long later (the phone keeps its own memory)")
    p.add_argument("--dnd-person-mode", choices=sorted(ZEN_MODES), default="off", metavar="MODE",
                   help="with --dnd-person-after, the mode the person leaves it in "
                        "(default off)")
    p.add_argument("--drop-after", type=float, default=0.0, metavar="SECONDS",
                   help="drop the first session this long after the welcome (a Wi-Fi "
                        "loss): the fake keeps serving and keeps its memory, so the "
                        "Mac reconnects to the same phone")
    p.add_argument("--secure-after", type=float, default=0.0, metavar="SECONDS",
                   help="after the phone window opens, a secure surface covers display 0: "
                        "send state.secure true and solid black frames for 5 s, then false "
                        "and the normal frames")
    p.add_argument("--stall-after", type=float, default=0.0, metavar="SECONDS",
                   help="after a stream's first frame, stop sending frames but keep the session up (a hung phone)")
    p.add_argument("--stall-for", type=float, default=0.0, metavar="SECONDS",
                   help="with --stall-after, send frames again after this long (the picture comes back)")
    p.add_argument("--power-locked-after", type=float, default=0.0, metavar="SECONDS",
                   help="with --stall-after, send power.locked when the stream stops: the "
                        "person's power press took the panel over (the Mac's grace)")
    p.add_argument("--rotate-after", type=float, default=0.0, metavar="SECONDS",
                   help="turn the screen to landscape this long after a phone window opens")
    p.add_argument("--mirror-unavailable", action="store_true", dest="mirror_unavailable",
                   help="answer a phone-mode window.open with error mirror_unavailable "
                        "(a phone that cannot capture display 0, docs/PROTOCOL.md)")
    p.add_argument("--window-refuse", metavar="CODE", default=None,
                   help="answer an app window.open with error CODE (app_disabled, "
                        "app_missing, or a code with no mapped sentence); no window opens")
    p.add_argument("--pair-cooldown", action="store_true", dest="pair_cooldown",
                   help="start inside the phone's post-deny window: refuse any "
                        "pair.request with error pair_cooldown (PAIR-5)")
    p.add_argument("--pair-cooldown-window", type=float, default=30.0,
                   metavar="SECONDS", dest="pair_cooldown_window",
                   help="the post-deny window (default 30 s, as Session.kt's PairCooldown)")
    p.add_argument("--deny", type=int, default=0, metavar="N",
                   help="deny the next N pairing prompts; each sends pair_denied and "
                        "opens the cooldown window, as the phone does")
    p.add_argument("--no-tls", action="store_true",
                   help="serve plaintext (the e2e plaintext refusal case: the "
                        "Mac must refuse to speak and never pair)")
    p.add_argument("--legacy-phone", action="store_true",
                   help="behave like a v1 phone (challenge after hello): the "
                        "v2 Mac surfaces the version mismatch and hangs up")
    p.add_argument("--dnd-person", choices=sorted(ZEN_MODES), metavar="MODE",
                   help="the phone starts in that Do Not Disturb mode, set by the "
                        "person (the restore rule must leave it alone)")
    p.add_argument("--dnd-unsupported", action="store_true",
                   help="act like a build without Focus support: state carries no "
                        "dnd and phone.dnd is an unknown message")
    p.add_argument("--ringer-unsupported", action="store_true",
                   help="act like a build without ringer support: state carries no "
                        "ringer and phone.ringer is an unknown message")
    p.add_argument("--hotspot-unsupported", action="store_true",
                   help="act like a phone that cannot run a hotspot: state carries no "
                        "hotspot and phone.hotspot is an unknown message")
    p.add_argument("--hotspot-fails", action="store_true",
                   help="refuse to start the hotspot (error hotspot_failed)")
    p.add_argument("--volume", type=int, default=6, metavar="LEVEL",
                   help="the music stream's starting level (default 6)")
    p.add_argument("--volume-max", type=int, default=15, metavar="LEVEL",
                   help="the music stream's maximum (default 15)")
    p.add_argument("--volume-unsupported", action="store_true",
                   help="act like a build without volume support: state carries no "
                        "volume/volumeMax and phone.volume is an unknown message")
    p.add_argument("--tls-identity", metavar="DIR", default=None,
                   help="TLS identity dir (cert.pem/key.pem; generated once); "
                        "default is next to --state, so restarts keep the pin. "
                        "A different dir is a rotated server certificate")
    p.add_argument("--clip-on-welcome", metavar="TEXT", default=None,
                   help="send TEXT as clip.set right after welcome, without asking the "
                        "gate (a phone that has not honoured clip.enable yet)")
    p.add_argument("--clip-copy", metavar="TEXT", default=None,
                   help="after welcome, copy TEXT on the phone like a person: sent as "
                        "clip.set only while the Mac's clip.enable is on, else recorded "
                        "as suppressed")
    p.add_argument("--clip-copy-after", type=float, default=2.0, metavar="SECONDS",
                   help="when --clip-copy happens, counted from welcome (default 2)")
    p.add_argument("--pull-clip", default="none",
                   choices=["text", "image", "sensitive", "none", "too_large", "unavailable", "silent"],
                   help="what a Paste from Phone (clip.pull, SHARE-21) finds on the phone's "
                        "clipboard; silent never answers (the Mac's timeout). Default none")
    p.add_argument("--pull-clip-text", default="pulled from the phone", metavar="TEXT",
                   help="the text --pull-clip text answers with")
    p.add_argument("--pull-clip-image", default=None, metavar="PATH",
                   help="the PNG/JPEG --pull-clip image answers with (default: a built-in 1x1 PNG)")
    p.add_argument("--pull-clip-delay", type=float, default=0.0, metavar="SECONDS",
                   help="wait this long before answering clip.pull")
    p.add_argument("--share", metavar="KIND:VALUE", action="append", default=[],
                   help="after welcome, share with the Mac like Share -> Send to Mac: "
                        "text:<text or URL>, image:<path to .png/.jpg> or file:<path to any file, "
                        "MIME guessed from its extension>; repeatable, sent in order")
    p.add_argument("--share-delay", type=float, default=2.0, metavar="SECONDS",
                   help="wait this long after welcome before the first --share")
    p.add_argument("--handoff-mode", choices=["moved", "fresh", "nothing"], default="moved",
                   help="what task.continue answers: the foreground app moved to the new "
                        "display, relaunched fresh (the move was refused) or nothing "
                        "continuable in the foreground")
    p.add_argument("--foreground-pkg", default="com.android.settings", metavar="PKG",
                   help="the package task.continue reports as the foreground app "
                        "('none' means nothing continuable)")
    p.add_argument("--ignore-ui-tree", action="store_true",
                   help="never answer ui.tree (the MCP tool must say so, not hang)")
    p.add_argument("--keyboard", action="store_true",
                   help="ui.tree adds the keyboard as a second layer (ime) without input "
                        "focus: its key row carries no focus (MCP-105)")
    p.add_argument("--relabel", action="store_true",
                   help="ui.press finds the Continue button relabelled \"Continue later\", so a "
                        "press with the tree's expect answers changed (#188)")
    p.add_argument("--tree-variant", action="store_true",
                   help="ui.tree adds a heading row and a covered button, and from the "
                        "second read drops the row with k 2 (MCP-71/72/73)")
    p.add_argument("--type-refuse", default=None, metavar="CODE", dest="type_refuse",
                   choices=["no_field", "not_supported", "no_window", "busy", "failed"],
                   help="ui.type answers this code and types nothing (MCP-109); also the "
                        "mode file's type-refuse=CODE word")
    p.add_argument("--navigate-refuse", default=None, metavar="CODE", dest="navigate_refuse",
                   choices=["launch_failed", "failed"],
                   help="link.navigate answers this code for a valid URL in an open window and "
                        "starts nothing (MCP-114); also the mode file's navigate-refuse=CODE word")
    p.add_argument("--ui-refuse", default=None, metavar="CODE", dest="ui_refuse",
                   choices=["locked", "secure"],
                   help="ui.tree, ui.press, ui.type and ui.scroll answer this code and do nothing: locked "
                        "on the Phone Mirror only (MCP-119), secure on every window (MCP-120); "
                        "also the mode file's ui-refuse=CODE word")
    p.add_argument("--ignore-ui-settle", action="store_true",
                   help="never answer ui.settle (a phone that cannot watch a display)")
    p.add_argument("--settle-ms", type=int, default=120, metavar="MS",
                   help="ui.settle answers settled after this many ms (default 120)")
    p.add_argument("--never-settle", action="store_true",
                   help="ui.settle answers still_changing (reason changes) at timeoutMs")
    p.add_argument("--settle-loading", action="store_true",
                   help="ui.settle answers still_changing (reason loading) at timeoutMs, "
                        "and ui.tree marks a spinner row loading")
    p.add_argument("--mode-file", metavar="PATH",
                   help="a file of words (never-settle, settle-loading, ignore-ui-settle, "
                        "close-on-back, hold-first-frame: a new window's first frame waits "
                        "12 s) read at each request, on top of those flags")
    p.add_argument("--close-on-back", action="store_true",
                   help="a nav back closes the stream with window.closed reason app_exited")
    p.add_argument("--ignore-task-front", action="store_true",
                   help="never answer task.front (the panel must keep its row hidden)")
    p.add_argument("--browser-pkg", action="append", default=[], metavar="PKG",
                   help="list this app with browser: true in apps (WIN-84); repeatable")
    p.add_argument("--custom-tab", action="store_true",
                   help="a browser's Custom Tab sits on top of the front app's task and of every "
                        "app window's (#443): task.front and window.title say browser: true; "
                        "also the mode file's custom-tab word, read at each request")
    p.add_argument("--page-url", default=None, metavar="URL",
                   help="answer page.front with this page (ok: true, exact: true); "
                        "without it page.front answers --page-code")
    p.add_argument("--page-code", default="no_page",
                   choices=["no_window", "no_page", "busy", "disabled", "not_available",
                            "locked", "screen_off"],
                   help="page.front's failure code when no --page-url is set (default no_page)")
    p.add_argument("--page-title", default=None, metavar="TITLE",
                   help="with --page-url, the title a Display-0 page.front and page.seen carry (PANEL-31, SHARE-26)")
    p.add_argument("--page-reading", action="store_true",
                   help="start with the phone's page-read switch on (SET-DEV-27; "
                        "page.state reports it after welcome, page.enable changes it)")
    p.add_argument("--unlocked", action="store_true",
                   help="report state.locked false (the fake is locked by default); "
                        "a Display-0 page.front answers `locked` without it")
    p.add_argument("--screen-off", action="store_true",
                   help="start with Display 0 dark (state.screen off); a Display-0 "
                        "page.front answers `screen_off`")
    p.add_argument("--ignore-page-front", action="store_true",
                   help="never answer page.front (the Mac's 3 s deadline must say so)")
    p.add_argument("--fs-root", default=os.environ.get("PD_FAKE_FS_ROOT"),
                   metavar="DIR",
                   help="serve read-only phone files from DIR (default: PD_FAKE_FS_ROOT, "
                        "else fs.* is refused)")
    p.add_argument("--fs-thumb", default=os.environ.get("PD_FAKE_FS_THUMB"),
                   metavar="FILE",
                   help="serve this JPEG for every fs.thumb (default: "
                        "PD_FAKE_FS_THUMB, else fs_no_thumb)")
    p.add_argument("--fs-thumb-mode", choices=["normal", "no_thumb", "hold", "hold_once"],
                   default="normal",
                   help="normal answers at once; no_thumb refuses; hold answers nothing "
                        "until fs.cancel; hold_once holds only the first thumb (the R-1 "
                        "retry check)")
    p.add_argument("--fs-thumb-hold-name", default=None, metavar="NAME",
                   help="hold every fs.thumb whose file has this name (the VM's "
                        "R-1 check holds lost.jpg while photo.jpg answers)")
    p.add_argument("--fs-thumb-delay-ms", type=int, default=0, metavar="MS",
                   help="make each fs.thumb take this long inside the one generator "
                        "(a slow phone, so a queued ask waits past 8 s)")
    p.add_argument("--fs-chunk-delay-ms", type=int, default=0, metavar="MS",
                   help="pause after each FS_DATA chunk (a slow phone, so a cancel "
                        "can land mid-file in the e2e check)")
    p.add_argument("--fs-write-delay-ms", type=int, default=0, metavar="MS",
                   help="pause after each incoming FS_DATA chunk of a write (a slow "
                        "phone, so the e2e check can kill it mid-write)")
    p.add_argument("--clip-done-delay", type=float, default=0.0, metavar="SECONDS",
                   help="wait this long before clip.image.done (the Pasting pill)")
    p.add_argument("--no-clip-done", action="store_true",
                   help="never answer clip.image.done (SHARE-16's timeout)")
    p.add_argument("--drop-ack-delay", type=float, default=0.0, metavar="SECONDS",
                   help="repeat the last drop.progress and hold the result this long, "
                        "so the phone's confirmation for the tail lands after the Mac "
                        "has sent everything (a slow phone)")
    p.add_argument("--notify-only", default=None, metavar="ID",
                   help="on notify.enable post only this shape (pd-a1 reply, pd-a2 "
                        "buttons, pd-a3 ongoing, pd-a4 code, pd-m1 picture, pd-m2 "
                        "refused picture, pd-l1/pd-l2 Live Updates, pd-n1/n2 plain); "
                        "the VM check needs one banner at a time")
    p.add_argument("--media", action="store_true",
                   help="serve 'Media part 2' (v0.2 #9): two sessions, artwork, a "
                        "seekable position and an absolute volume; media.choose picks")
    p.add_argument("--older-phone", action="store_true",
                   help="pretend a phone that predates 'Media part 2': only today's "
                        "media.state, no media.sessions, no artwork, no canSeek/volume")
    p.add_argument("--notify-no-access", action="store_true",
                   help="answer notify.enable with notify.state {on:false, "
                        "reason:'no_access'} and post nothing (the phone's listener "
                        "grant was refused; docs/design/notify.md)")
    p.add_argument("--notify-media", action="store_true",
                   help="on notify.enable also post the picture and Live Update shapes "
                        "(pd-m1, pd-m2, pd-l1, pd-l2) and advance pd-l1 every 2 s")
    p.add_argument("--notify-rejoin", action="store_true",
                   help="on notify.enable post two live rows (pd-r1, pd-r2); their state "
                        "moves after a few seconds with nothing sent, and a later enable "
                        "answers with the active set and notify.snapshot (ISS-5, NOTIFY-1)")
    p.add_argument("--notify-quiet", action="store_true",
                   help="on notify.enable post one key ten times, the first alerting and "
                        "the nine updates not (NOTIFY-19; a progress bar's wire)")
    p.add_argument("--notify-groups", action="store_true",
                   help="on notify.enable send the group wire (NOTIFY-20): a child, its "
                        "skipped summary, a lone summary, then a child that removes it")
    p.add_argument("--notify-badge", action="store_true",
                   help="on notify.enable also post one picture post and one icon-only post "
                        "for an app whose icon the fake serves (NOTIFY-22)")
    p.add_argument("--resize-delay-ms", type=int, default=0, metavar="MS",
                   help="hold back a window's new VIDEO_CONFIG this long after "
                        "window.resize (the Mac's live-resize fill); 0 answers at once")
    p.add_argument("--config-every", type=float, default=0.0, metavar="SECONDS",
                   help="re-send the stream's last VIDEO_CONFIG every N seconds without "
                        "restarting the encoder (the real phone's config on a resume); the "
                        "deltas that follow reference the pre-config chain")
    p.add_argument("--max-windows", type=int, default=4, metavar="N",
                   help="state.maxWindows: the most app windows at once (WIN-32)")
    p.add_argument("--max-macs", type=int, default=3, metavar="N",
                   help="how many Macs the phone serves at once; one more hears `full` (PAIR-43)")
    p.add_argument("--lock-source", choices=["keyguard_listener", "broadcast",
                                             "app_relay", "initial_read"],
                   default="initial_read", metavar="SOURCE",
                   help="state.lockSource: which source reported the locked value "
                        "(default initial_read)")
    p.add_argument("--report-task-after", type=float, default=0.0, metavar="SECONDS",
                   dest="report_task_after",
                   help="once per process, N seconds after the first app window: report a "
                        "fresh task of that app as window.task (WIN-44)")
    p.add_argument("--report-task-pkg", default=None, metavar="PKG", dest="report_task_pkg",
                   help="with --report-task-after: the reported task is another app's, PKG, "
                        "arriving in an app window (WIN-89); when PKG already has a window the "
                        "report carries targetStream, as the phone's redirect does")
    p.add_argument("--refuse-adopt", action="store_true", dest="refuse_adopt",
                   help="answer every window.adopt with error cannot_adopt (WIN-46)")
    p.add_argument("--refuse-release", action="store_true", dest="refuse_release",
                   help="answer every task.release with error cannot_return (WIN-83)")
    p.add_argument("--moved-to-phone-after", type=float, default=0.0, metavar="SECONDS",
                   dest="moved_to_phone_after",
                   help="after an adopt of the reported task, close its source stream with "
                        "window.closed reason=moved_to_phone (WIN-49)")
    p.add_argument("--force-too-many-windows", action="store_true",
                   dest="force_too_many_windows",
                   help="answer every newInstance window.open with too_many_windows, below the cap")
    p.add_argument("--label-after-window", type=int, default=0, metavar="N",
                   help="rename the app's tasks once N of its windows are open (WIN-28)")
    p.add_argument("--label-pkg", default="com.android.chrome", metavar="PKG",
                   help="which app's tasks --label-after-window renames")
    p.add_argument("--label-to", default="Docs", metavar="TEXT",
                   help="comma-separated task labels, one per window")
    p.add_argument("--no-resize-ack", action="store_true",
                   help="answer window.resize like the old build: no "
                        "window.resize.ack, and a same-size dpi change sends no "
                        "new VIDEO_CONFIG (the phone says nothing back)")
    return p


def add_duplicate_launcher(no_label_pkg):
    """The fixture for the Deck's empty slot: one package reachable through two
    launcher activities (a dual-messenger clone looks exactly like this to the
    launcher), plus optionally an entry with an empty label."""
    APPS.append({"pkg": "com.android.settings", "label": "Settings (work)",
                 "activity": "com.android.settings/.SettingsWork"})
    APPS.sort(key=lambda a: a["label"].lower())
    if no_label_pkg:
        for app in APPS:
            if app["pkg"] == no_label_pkg:
                app["label"] = ""


def main(argv=None):
    args = build_parser().parse_args(argv)
    if args.video_sizes:
        parts = [int(part) for part in args.video_sizes.split(":")]
        if len(parts) != 3 or min(parts) <= 0:
            raise SystemExit("--video-sizes needs KEY:DMIN:DMAX, all positive")
        args.video_sizes = tuple(parts)
    add_demo_apps(args.demo_apps, args.no_icon_every)
    if args.dup_launcher or args.no_label_app:
        add_duplicate_launcher(args.no_label_app)
    phone = FakePhone(args)
    if phone.fp_hex:
        print("fakephone identity fp: %s" % phone.fp_hex, file=sys.stderr)
        sys.stderr.flush()

    def _sig(_signum, _frame):
        phone._stop.set()
        if phone._srv is not None:
            try:
                phone._srv.close()
            except OSError:
                pass

    signal.signal(signal.SIGINT, _sig)
    signal.signal(signal.SIGTERM, _sig)
    try:
        phone.run()
    except OSError as exc:
        if exc.errno not in (errno.EBADF, errno.EINVAL):
            raise
        phone.shutdown()
    return 0


if __name__ == "__main__":
    sys.exit(main())
