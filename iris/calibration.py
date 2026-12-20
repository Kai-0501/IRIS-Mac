"""Generate deterministic text-only imatrix input. No real screens or voice data."""
import json
import random
from .core import Scene, Control
from .model import payload

rng = random.Random(1526)
panels = [
    ["Zoom In", "Zoom Out", "Actual Size", "Fit Page", "Rotate", "Crop"],
    ["Next", "Previous", "Repeat", "Shuffle", "Pause", "Resume"],
    ["Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"],
    ["Fonts", "Alignment", "Paragraph", "Spacing", "Bullets", "Indent"],
    ["上一页", "下一页", "书签", "目录", "放大", "缩小"],
    ["Export", "Open", "Revert", "History", "Templates", "Import"]]
for i in range(400):
    labels = rng.sample(rng.choice(panels), 6)
    j = rng.randrange(6)
    control = labels[j]
    goal = rng.choice(["Find ", "Where is ", "点 ", "Show me ", "Can show me "]) + control
    if i % 5 == 0:
        goal = rng.choice(["Never mind", "Leave it", "Where is the other one?", "不要了"])
    ui = Scene(tuple(Control(f"n{k+1}", s) for k, s in enumerate(labels)))
    items = payload(goal, ui)["messages"]
    for item in items:
        print(item["role"] + "\n" + item["content"])
    print("assistant\n" + json.dumps({"target": "" if i % 5 == 0 else f"n{j+1}"}))
