# Orchestrator: container-aware launch and a frontend/backend split

Status: proposal. Nothing here is implemented.

This note is written from a quick read of `dials_streaming` (launch path,
`slurm_launch.py`, `Orchestrator.py`, `Display.py`) and from conversation with the
maintainer. It has **not** been checked against the cctbx.xfel GUI code
(`StreamingSentinel`, `xfel.ui`), which lives outside that repo. The maintainers know
their code better than we do, so treat every claim about the code as something to
confirm, and every design choice as a starting point for discussion.

## Background

- The orchestrator is designed to run on a login node, or on a controlling compute node
  inside an interactive allocation. It launches "pools" (NodeUnits) on compute nodes via
  `srun` (inside an allocation) or `sbatch` (per node, or bundled per group).
- At NERSC the pools run under a high-priority realtime queue that preempts other work,
  so consumers are ready when the beam arrives.
- Our test workflow here runs everything inside one container. In that setup,
  `deployment.mode=local` runs NodeUnit in the orchestrator's own process, so the number
  of workers is bounded by that container's CPU count.
- According to the maintainer, the orchestrator cannot currently scale dynamically
  (adding and removing groups while running). We suspect the launcher paths are not
  covered by a reliable test plan yet (see Phase 0).

## Launch mechanisms: trade-offs

Stream consumers are independent. Each worker pulls from its own endpoint and the
workers do not communicate, so MPI is only a launch mechanism here.

| Mechanism | Strengths | Weaknesses |
|---|---|---|
| Local fork / multiprocessing | Simple, no scheduler. | One node; in a container, bounded by the cgroup CPU limit. |
| `srun` steps inside an allocation | Fast launch, accounted, cgroup-limited, cancelled with the job. | Bounded by the allocation; needs the Slurm client where the orchestrator runs. |
| `sbatch` per pool or group | Elastic beyond one allocation; each pool scheduled (and preempted in) independently; nodes released when the pool ends. | Queue and preemption latency per pool; submit-rate limits and slurmctld load; needs a persistent orchestrator. |
| `MPI_Comm_spawn` | Native MPI dynamic processes. | Poor Slurm/PMIx support, cannot exceed the allocation, workers share fate. No benefit for independent consumers. Not recommended. |
| One static `srun`/MPI launch | Lowest overhead. | No elasticity. |
| Nested scheduler (Flux, Parsl, pilot jobs) | High-rate spawning inside an allocation. | New dependency and operational surface. |
| ssh to nodes | Easy. | Bypasses cgroups, accounting and cleanup. Avoid. |

The maintainer's model (orchestrator on a login or control node, one `sbatch` per pool)
suits the realtime queue and is the right default. The orchestrator itself should stay
outside the container, and the launcher should be container-aware.

## Phase 0: launcher test plan (prerequisite)

Dynamic scaling is reported as not working. Before changing the launcher, establish what
works today and keep it working. Suggested contents:

- Unit tests for the pure builders in `slurm_launch.py` (sbatch header, node command,
  group script). These are already pure functions and easy to snapshot.
- An e2e test against stub `sbatch`/`srun`/`scancel`/`scontrol` executables that record
  their invocations, or run the scripts locally. This lets CI exercise: the group
  bookkeeping, `add_group`, `remove_group`, `shutdown` ordering, a node dying, and a job
  leaving the queue before the ControlHub registers.
- A manual test on a real allocation, marked slow, for the paths a stub cannot cover
  (signal propagation through `srun`, `--exact` and `--nodelist` pinning).
- A written list of what "dynamic scaling works" means (add N nodes, remove N nodes,
  repeat, with data flowing), so the failures are reproducible.

## Phase 1: container-aware launch

Goal: the orchestrator runs on the host (login or control node) with the Slurm client,
and only the workers run in the container that holds the cctbx/dials build.

- Add a launch-prefix setting (for example `deployment.node_launcher`): a command such as
  `apptainer exec --bind ... image.sif`, `podman-hpc run ...` or `shifter ...`.
  `build_node_cmd_args` prepends it. `cctbx_source_script` remains the non-container
  fallback.
- Wrap each `srun` step, not the whole sbatch script. The group script derives the control
  IP from `HOSTS[0]` through shell expansion, which must stay outside the container.
- Container details to settle: bind mounts (data, config and the shared params file),
  environment passthrough (`SLURM_*`, endpoints), host networking, GPU flags, and
  pre-staged images on a parallel filesystem so pool start time is not dominated by an
  image pull.
- Make worker counts explicit in remote mode. `_compute_workers_per_node` calls
  `psutil.cpu_count` on the orchestrator's own host, which is wrong when that host is a
  login node. Require `deployment.cpus_per_node`, or let each node report its own count.
- Verify signal handling: NodeUnit relies on SIGTERM reaching it for graceful shutdown;
  container runtimes differ in how they forward signals.

## Phase 2: lightweight orchestrator (optional, larger)

The orchestrator's imports pull in cctbx more than it needs: `phil.py` imports
`libtbx.phil` and one `dxtbx` symbol, and the CLI uses `dials.util.options`. A remote-only
orchestrator needs only `zmq`, `cbor2`, `psutil` and the PHIL parameter tree. Splitting
the PHIL scope into a module that imports only `libtbx.phil` (and replacing the dials
argument parser) would let the orchestrator run without the full build. Whether
`libtbx.phil` can be installed on its own is unverified. This is the maintainers' call and
is not needed for Phase 1.

## Phase 3: frontend/backend split

Motivation: the GUI is usually used from a remote desktop at the HPC site, and a
laptop-local GUI is desirable. Today the cctbx.xfel GUI embeds the Orchestrator in-process
(`start()` is separated from `run()` for this) and drives it by method calls, so the run
dies with the GUI.

### Sketch

```
 laptop / remote desktop                    login node or control node
+--------------------------+   command    +------------------------------+
| GUI                      |   channel    | Orchestrator backend         |
|  RemoteOrchestrator      | <==========> |  OrchestratorServer          |
|  (same method signatures)|  (cbor/ZMQ)  |  Orchestrator core (today's) |
+--------------------------+              |   - srun/sbatch/scancel      |
                                          |   - group bookkeeping        |
                                          |   - ControlHub ROUTER        |
                                          +--------------+---------------+
                                                         | ROUTER/DEALER
                                                         v
                                                  ControlHub, pools
```

- **Interface.** A Python `Protocol` covering what the GUI needs: `start`, `add_group`,
  `remove_group`, `request_status`, `shutdown`, and the transfer commands. The method list
  should come from the maintainers, who know what `StreamingSentinel` calls.
- **Backend.** The current `Orchestrator`, plus an `OrchestratorServer` that exposes a
  command ROUTER in place of the stdin prompt. The ControlHub protocol does not change:
  the ControlHub still dials out to the orchestrator's ROUTER.
- **Frontend.** A `RemoteOrchestrator` client with the same signatures. An in-process mode
  is kept so the embedded flow and existing tests are unchanged. The CLI becomes a client
  of the same channel.
- **Precedent.** The display rendezvous is already a small typed-cbor request/reply
  service on its own ROUTER.

### Design questions

- **Blocking semantics.** The present design relies on a single thread owning the command
  socket and synchronous calls. Remote calls need timeouts, retry and idempotency rules,
  and a "backend busy" reply.
- **State on reconnect.** The backend is the source of truth; the frontend is stateless
  and fetches a status snapshot on connect. Run state also lives in MySQL.
- **Multiple frontends.** Several read-only observers, one controller.
- **Authentication.** The channel submits jobs, so it must not be openly exposed. Start
  with an SSH tunnel; consider mTLS with `certified` identities later.
  Note that on shared nodes (e.g. an HPC login) you should use UNIX sockets
  to maintain user-scope (e.g. ssh -L /run/user/<local uid>/<system>.sock:/run/user/<remote uid>/remote.sock).
- **Backend lifecycle and discovery.** Who starts it, and where it runs (a login-node
  daemon may conflict with site policy; a small control-node allocation is an
  alternative).
- **LCLS StreamManager.** It uses the xfel DB adapter and currently starts only from the
  CLI `run()`. Placing it in the backend seems natural but needs the maintainers' input.
- **Protocol versioning.** Frontend and backend will come from different installs.

## Phase 4: laptop-side display

The live Display connects out to the orchestrator for the ControlHub address, then
subscribes to each Broker's sampled image feed and the ControlHub broadcast feed. It
does not touch worker state, so it can run anywhere with network reachability.

- Compute nodes are generally not reachable from outside the site. A relay on the login
  node that fans in the Broker feeds and republishes them on one port is preferable to
  per-node tunnels. The repo's proxy component and its connection diagrams are a
  starting point.
- Check feed bandwidth and sampling rate for a WAN link.
- The laptop needs a full cctbx/dials install.

## Ordering and risk

| Phase | Depends on | Notes |
|---|---|---|
| 0 Test plan | none | Do first; unblocks everything and may explain the scaling problem. |
| 1 Container launch | 0 | Small diff in `slurm_launch.py` and `phil.py`. |
| 2 Light orchestrator | 1 | Optional; touches the maintainers' import structure. |
| 3 Frontend/backend | 0 | Needs the GUI owners; largest design surface. |
| 4 Laptop display | none (networking) | Independent of 3, but benefits from it. |

## Open items for the maintainers

- Why dynamic scaling does not work today, and what a passing scaling test looks like.
- The exact set of Orchestrator methods and attributes the cctbx.xfel GUI uses.
- Whether a login-node daemon, or a control-node allocation, is acceptable at the target
  sites.
- Whether the `libtbx.phil` slice can be installed without the full build.
