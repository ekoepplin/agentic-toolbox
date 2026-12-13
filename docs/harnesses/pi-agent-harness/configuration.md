# Configuring pi

pi keeps its configuration in `~/.pi/agent/`. Two files matter for this repo:

| File | Holds | Seeded by dock? |
|---|---|---|
| `models.json` | Providers + models (endpoints, wire API, reasoning flags, cost) | Yes — `vllm-hpzgx` (`qwen`, `qwen3.8-flash-next-a5b`) and `llamacpp-hpzgx` (`flint`) blocks |
| `settings.json` | `defaultProvider`, `defaultModel`, `skills[]`, extension `packages[]` | Yes — defaults + skill paths |

Both are plain JSON and re-read on demand (`models.json` reloads every time you
open `/model` — no restart needed).

## Two places config lives

pi runs in two environments, and each has its **own** `~/.pi/agent/` (they are
not shared — the container has its own home):

1. **Host (your Mac).** You hand-edit `~/.pi/agent/models.json` yourself. The
   endpoint is reached over the SSH tunnel at `localhost:8000`. This is the path
   in [connecting-local-models.md](./connecting-local-models.md) — the qwen
   providers currently registered on the host live here.
2. **Docked workbench (container).** `.devcontainer/scripts/dock.sh` **seeds**
   the container's `models.json` and `settings.json` on every workbench start.
   The endpoint is reached via `host.docker.internal:8000` (the tunnel is on the
   host's loopback, unreachable as `localhost` from inside the container).

**Key consequence:** editing the host's `models.json` does *not* propagate a new
provider into the workbench. The container is seeded from `dock.sh`, not from
your host file. To make config available in **both** places you edit both — see
below.

## Adding config on the host

Add or extend `~/.pi/agent/models.json` directly, then verify with `/model`.
The full walkthrough (bringing the endpoint up, reading the served model id,
the `compat` flags a Qwen3 reasoning model needs, making it the default) is in
[connecting-local-models.md](./connecting-local-models.md). That doc is the
reference for the shape of a provider/model entry.

## Adding config that survives a dock

The dock seed is an **idempotent upsert** (`dock.sh`, `seed_models` /
`seed_settings`): it sets the keys it owns and leaves every other key the user
added untouched. It rewrites the file only when the content actually changes, so
re-docking is a no-op when already in sync.

### Host models are mirrored

The compose file stages the Mac's `~/.pi/agent/models.json` read-only at
`/tmp/pi-models.json.host`. On every start `dock.sh` (`mirror_host_models`)
copies each of its providers into the container config, rewriting a
`localhost` / `127.0.0.1` `baseUrl` to `host.docker.internal`. Models merge by
`id` into a provider of the same name (host entry wins), so the seeded
`vllm-hpzgx/qwen` default stays. The container's model picker therefore matches
the Mac's: to add a model, add it to the host's `models.json` and restart the
workbench (or re-run `dock.sh`).

The host file must exist before `docker compose up` — Docker creates a missing
bind source as an empty directory. A provider removed on the Mac stays in the
container config until the container is recreated.

The seed in `seed_models` remains the fallback for workbenches without the
staged file (older compose files), and the `qwen` default `seed_settings` points
at.

## Related config

- **Extensions** are pinned separately in `.devcontainer/pi-extensions.lock` and
  installed after the config is seeded — see [pi-extensions.md](./pi-extensions.md).
- **Skills** are exposed to pi via the `skills[]` array in `settings.json`,
  which `dock.sh` points at the base's shipped skills (`skills/`) and the
  curated vendored links (`.claude/skills/`) — not the raw `.agents/skills/`
  clone, which would expose upstream drafts (see `ralph-on-pi.md` §2).

## Validate

After changing either file:

```bash
# 1. The file is still valid JSON (a truncated/comma-broken file makes pi ignore it)
python3 -m json.tool ~/.pi/agent/models.json > /dev/null && echo "models.json OK"

# 2. pi actually lists the provider/model (host)
pi -p --provider <provider> --model <model> --no-tools --no-session "Say: ready"
# -> ready

# 3. The dock seed is well-formed and idempotent (safe to re-run; reports
#    "in sync" or "updated", never errors)
bash .devcontainer/scripts/dock.sh
```

Inside the workbench, repeat step 2 against the seeded provider to confirm the
`host.docker.internal` endpoint resolves.

## References

- [connecting-local-models.md](./connecting-local-models.md) — provider/model entry shape, endpoint bring-up, `compat` flags
- [devcontainer-pi-support-plan.md](./devcontainer-pi-support-plan.md) — the devcontainer pi plan (seeded `models.json`, pinned extensions)
- [pi-extensions.md](./pi-extensions.md) — pinned extension set + runtime deps
- pi docs — models & providers: <https://pi.dev/docs/latest/models>
