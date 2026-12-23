# Launch on GPU Zero

Launch a training run on [GPU Zero](https://gpuzero.dev) from a GitHub Actions
workflow, at the commit the workflow runs for. No secret to keep on GitHub: the
job proves which repository it is with the token GitHub signs for it.

## Before the first launch

1. In GPU Zero, open **Projects**, connect GitHub and choose this repository.
2. In **Billing**, set the month's budget. Runs from a workflow count in it.
3. `main` can launch from the start. To launch from other branches, add them
   in **Settings**, under GitHub Actions.

## The workflow

`.github/workflows/gpuzero.yml`:

```yaml
name: Train

on:
  push:
    branches: [main]
  workflow_dispatch:

permissions:
  id-token: write # lets the job prove which repository it is

jobs:
  train:
    runs-on: ubuntu-latest
    steps:
      - uses: gpuzero-dev/launch@v1
        with:
          script: train.py
          gpu: H100
          gpus: 1
          params: '{"lr": 0.001, "steps": 2000}'
          secrets: |
            HF_TOKEN
          on-running: cancel
```

The job ends as soon as the run is launched: it does not wait for the training.
A workflow run for a tag or a pull request cannot launch.

## Inputs

| Input | |
|---|---|
| `script` | **Required.** The Python file to run, by its path in the repository |
| `kind` | `run` (default), or `fork` to start from another run's checkpoint |
| `run` | For a fork, the run it starts from |
| `from-step` | For a fork, the checkpoint's step; the newest one when left out |
| `name` | The run's name; one is made up when left out |
| `gpu` | The GPU, such as `H100`; the workspace's own list when left out |
| `gpus` | How many, 1 to 8; one when left out |
| `params` | The script's parameters, as a JSON object. A fork keeps its source run's, with these over them |
| `secrets` | Names of the workspace's secrets, one per line. A fork that gives none keeps its source run's |
| `depends-on` | Databank entries the run needs, one per line; those not ready are prepared first |
| `on-running` | When a run this workflow launched is still going: `queue` (default) waits for it, `cancel` stops it, `skip` launches nothing |
| `workspace`, `project` | Which one, when the repository is connected to more than one |

## Outputs

| Output | |
|---|---|
| `run` | The run launched, or the one still going when it was skipped |
| `state` | `queued`, `waiting` or `skipped` |

## Who can launch

Whoever can push to an allowed branch can start runs that spend the month's
budget and read the secrets the workflow names. Protect those branches.
