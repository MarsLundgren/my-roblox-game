# Walker Simulator

A Roblox walker simulator built around your own walker model (default
designation **RW-7**). You deploy a two-legged recon walker, pilot it from
its cockpit, and use it in a training range.

Features include:
* procedural foot IK on any terrain;
* a server-authoritative engine, damage, shield and weapon simulation;
* a multi-stage target lock;
* persistent pilot statistics and customization;
* a fully original, synthesised sound library.

| Document | Contents |
| --- | --- |
| [docs/INSTALL.md](docs/INSTALL.md) | building the place, importing the meshes, uploading the sounds, DataStores, admins, controls |
| [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) | how the server, client and shared code fit together |
| [docs/FEATURES.md](docs/FEATURES.md) | status of every system, and what has not been tested |
| [docs/TESTING.md](docs/TESTING.md) | automated checks and the in-Studio checklist |
| [docs/AUDIO.md](docs/AUDIO.md) | the sound library and its tools |
| [docs/SPEC.md](docs/SPEC.md) | the original design brief |

## Quick start

```bash
rojo build -o walker.rbxl      # then open walker.rbxl in Roblox Studio
# or: rojo serve  (and connect from the Rojo plugin)
tools/check/all.sh             # build + type check + unit tests + audio verify
```
