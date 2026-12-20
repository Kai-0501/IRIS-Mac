"""Executable specification for a single, revocable, in-memory action."""
from dataclasses import dataclass, field
import json
import math
import re
import time
import unicodedata


@dataclass(frozen=True)
class Control:
    id: str
    label: str
    role: str = "button"
    enabled: bool = True
    sensitive: bool = False


@dataclass(frozen=True)
class Scene:
    controls: tuple[Control, ...]
    version: int = 0
    app: str = "local.iris.lab"
    window: int = 1
    pid: int = 100
    locked: bool = False

    def visible(self):
        if self.locked:
            return {}
        ids = [c.id for c in self.controls]
        if len(set(ids)) != len(ids) or len(ids) > 32:
            raise ValueError("ambiguous snapshot")
        return {c.id: c for c in self.controls if c.enabled and not c.sensitive
                and c.role in {"button", "checkbox", "tab"} and c.label.strip()
                and len(c.label) <= 64 and re.fullmatch(r"n[1-9][0-9]?", c.id)
                and all(unicodedata.category(ch)[0] != "C" for ch in c.label)}


def norm(s):
    return " ".join(unicodedata.normalize("NFKC", s).casefold().split())


def exact(goal, scene):
    """None means the local model may rank. Empty string means mandatory abstention."""
    query = re.fullmatch(r"(?:show|highlight|press|click|find|select|点|显示)\s+(.+)", norm(goal))
    if not query:
        return None
    matches = [c.id for c in scene.visible().values() if norm(c.label) == query[1]]
    return None if not matches else (matches[0] if len(matches) == 1 else "")


def unique_pairs(pairs):
    out = dict(pairs)
    if len(out) != len(pairs):
        raise ValueError("duplicate field")
    return out


def decode(raw, scene):
    if not isinstance(raw, str) or len(raw) > 128:
        raise ValueError("invalid size")
    obj = json.loads(raw, object_pairs_hook=unique_pairs)
    if type(obj) is not dict or set(obj) != {"target"} or type(obj["target"]) is not str:
        raise ValueError("invalid proposal")
    key = obj["target"]
    visible = scene.visible()
    if key and key not in visible:
        raise ValueError("unknown control")
    if key and sum(norm(c.label) == norm(visible[key].label) for c in visible.values()) != 1:
        return ""
    return key


@dataclass(frozen=True)
class Ticket:
    epoch: int
    scene: Scene
    goal: str
    mode: str
    deadline: float


@dataclass
class Gate:
    clock: object = time.monotonic
    epoch: int = 0
    active: Ticket | None = None
    pending: str = ""
    history: list[str] = field(default_factory=list)

    def stop(self):
        self.epoch += 1
        self.active = None
        self.pending = ""

    def start(self, scene, goal, mode="guide"):
        self.stop()
        if mode not in ("guide", "act") or not scene.visible() or not 0 < len(goal.strip()) <= 256:
            raise ValueError("invalid request")
        self.active = Ticket(self.epoch, scene, goal, mode, self.clock() + 10)
        return self.active

    def check(self, ticket, now):
        if self.active is None or ticket is not self.active:
            raise ValueError("revoked")
        if self.clock() >= ticket.deadline or now != ticket.scene:
            self.stop()
            raise ValueError("expired or changed")

    def propose(self, ticket, live, raw):
        self.check(ticket, live)
        if self.pending:
            self.stop()
            raise ValueError("second proposal")
        try:
            target = decode(raw, live)
        except ValueError:
            self.stop()
            raise
        if not target:
            self.stop()
            return "clarify"
        if ticket.mode == "guide":
            self.stop()
            return "highlight " + target
        c = live.visible()[target]
        # Synthetic app contract only. Never grant privileges using an AX title.
        if live.app != "local.iris.lab" or (target, c.label, c.role) not in {
                ("n1", "Grid", "checkbox"), ("n2", "List", "tab"), ("n3", "Cards", "tab")}:
            self.stop()
            return "manual"
        self.pending = target
        return "review " + target

    def approve(self, ticket, live, selected):
        self.check(ticket, live)
        key = self.pending
        self.stop()
        if not key or key != selected:
            raise ValueError("unbound approval")
        self.history.append(key)  # sole simulated effect
        return key


def map_point(x, y, crop, window):
    """Normalized 0..1000 point to global top-left points. Crop uses window fractions."""
    a, b, w, h = crop
    left, top, width, height = window
    if (not all(type(v) in (int, float) and math.isfinite(v) for v in (x, y, *crop, *window))
            or not (0 <= x < 1000 and 0 <= y < 1000 and 0 <= a < a+w <= 1
                    and 0 <= b < b+h <= 1 and width > 0 and height > 0)):
        raise ValueError("invalid geometry")
    return left + (a+w*x/1000)*width, top + (b+h*y/1000)*height
