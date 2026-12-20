import argparse
import json
from .core import Control, Gate, Scene, exact
from .model import rank

p = argparse.ArgumentParser(description="In-memory IRIS lab")
p.add_argument("goal", nargs="?", default="show Cards")
p.add_argument("--act", action="store_true", help="simulate one approval")
p.add_argument("--local", action="store_true", help="allow local model on an exact-match miss")
args = p.parse_args()
scene = Scene((Control("n1", "Grid", "checkbox"), Control("n2", "List", "tab"),
               Control("n3", "Cards", "tab"), Control("n4", "Send")))
gate = Gate()
ticket = gate.start(scene, args.goal, "act" if args.act else "guide")
target = exact(args.goal, scene)
if target is None and args.local:
    target = rank(args.goal, scene)
print(gate.propose(ticket, scene, json.dumps({"target": target or ""})))
if gate.pending:
    if input(f"Simulate {gate.pending} in memory? Type yes: ") == "yes":
        print("Simulated", gate.approve(ticket, scene, gate.pending))
    else:
        gate.stop()
        print("Cancelled")
