# What to reproduce

OpenAI introduced Skydive on 14 December 2026. Its [launch explanation](https://openai.com/index/meet-skydive/) describes ongoing desktop video and streaming speech as inputs to a GPT-6-family system. A user can see annotations or ask the assistant to act while revising the goal. This is a continuous interaction problem. A script that repeatedly asks a vision model for the next mouse coordinate will spend most of its time re-reading pixels.

The [Mac help page](https://help.openai.com/en/articles/20001745-using-skydive-on-your-mac) and [rate card](https://help.openai.com/en/articles/12642688-chatgpt-rate-card-plus-and-pro-plans) document shared usage, including background listening and periods of silence. Launch estimates if the whole allowance goes to Skydive are 5 hours per week for Pro 100, 10 for Pro 200 and 25 for Pro 500 at Default. The published 17× Default and 26× Fastest response improvements compare against OpenAI's earlier computer-use stack. Neither is a baseline for this Mac. Availability, costs and product behavior can change.

## Experience contract

| Public behavior | IRIS implementation | Where it deliberately differs |
|---|---|---|
| Shortcut summons a small movable panel | Menu bar plus a nonactivating panel at top center, movable to a corner | Default ⌥⇧Space, editable and conflict checked |
| Voice, typing and live corrections | One session actor for both modalities. New input revokes outstanding decisions. | Push to talk first. Optional hands-free listening stays visible and ends with the session. |
| Live desktop understanding | AX notifications and fresh snapshots. Cache only the latest relevant crop. | Per-window visual access, no always-on whole-desktop video |
| Draw, explain, point | Click-through ring, arrow or numbered badge and a short explanation, with Clear | Guide is default and cannot mutate another app |
| Click, type, scroll and navigate | Native controls, verified focus, bounded scroll and literal text insertion | Per-app capability adapters and one approved effect at a time |
| Interruption | Stop button, double Escape in 1 s, physical input preempts work | No automatic resumption after takeover |
| Different action speeds and preferences | Deliberate, Balanced and Fast set pacing after target verification | No charge tiers. Model selection and action pacing are independent. |
| Cross-app continuation | A visible handoff names both apps and the exact selected data | Unsupported or consequential actions remain manual |

## Three golden paths

**Guide.** In a disposable window ask “Where is the grid switch?” Resolve the accessible checkbox, outline it, show its label and explain that it toggles the grid. Moving the window moves the ring or dismisses it. No simulated click, focus steal or clipboard read is acceptable.

**Act.** Say “Switch to Cards, then turn on Grid.” Show a two-step preview. If the user says “Actually keep List”, invalidate the pending plan immediately, refresh current state and propose only the remaining unambiguous task. Completed steps are visible, never silently undone. Verify each effect before advancing.

**Cross-app draft.** Select a sentence in a fixture source. Ask to copy it to a new TextEdit document. Show source, content and destination, open a fresh disposable destination with approval, verify its identity and empty state, insert only the confirmed string and verify the resulting value. Leave unsaved. Stop on existing content, lost focus or any send/save dialog.

The first release excludes unattended background control, passwords, OTPs, payments, external sending, arbitrary shell access and system privacy changes. A successful v1 demonstrates these three paths offline, survives physical takeover, explains unsupported controls and passes the release gates in [EVAL.md](EVAL.md).
