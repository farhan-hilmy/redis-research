# Redis Research

Small, reproducible Redis experiments, published as a website with
[Quarto](https://quarto.org) and GitHub Pages.

Each **topic** asks one question about Redis. It runs in its own Docker
project, saves raw measurements as CSV, and has one web page that reads those
CSVs. Pages never connect to Redis, so the site builds anywhere.

## Layout

```
_quarto.yml               site config (sidebar is built automatically from topics/)
index.qmd                 home page: table of all topics
topics/
  _template/              copied by scripts/new-topic.sh (never published)
  replication/            1 primary + 2 replicas
  cluster/                3 primaries + 3 replicas
    docker-compose.yml    containers for this topic only
    run.sh                ./run.sh up | health | bench | down | status | logs
    index.qmd             the page: Question, Background, Setup, Method,
                          Results, Limitations, References
    results/              raw CSV output (bench-*.csv, health-*.csv)
    topic.env             (optional) overrides for this topic, e.g. BENCH_REQUESTS
shared/
  versions.env            pinned Redis image + CPU/memory limits
  benchmark/lib.sh        shell helpers every run.sh uses
  benchmark/bench.env     default benchmark size (kept short)
  benchmark/report.py     reads results/*.csv for the pages
  references.bib          sources (official Redis docs)
scripts/new-topic.sh      create a topic from the template
_freeze/                  saved page output (committed; lets CI skip running code)
```

## Requirements

- Docker (Docker Desktop on Windows/macOS) with Docker Compose v2
- Bash (Git Bash on Windows)
- Quarto, and Python 3 with `pip install -r requirements.txt` (only to render pages)

Podman works too: the scripts use whichever engine the `docker` CLI talks
to, and every result file records the engine. For example:
`export DOCKER_CONTEXT=podman-machine-default`.

## Run a topic

```bash
cd topics/replication
./run.sh up      # start containers and wait until healthy
./run.sh bench   # health check + short benchmark -> results/*.csv
./run.sh down    # stop and remove containers
```

Each topic uses its own Docker project name, `redis-research-<topic>`, and
publishes no ports, so topics never clash and can run at the same time.

## Add a topic

```bash
scripts/new-topic.sh persistence "Persistence: RDB vs AOF"
```

This copies `topics/_template` to `topics/persistence`, sets the title and
today's date, and refuses to overwrite an existing topic. Then:

1. Edit `docker-compose.yml` and `run.sh` (the `up`, `health` and `bench` functions).
2. Write the page in `index.qmd`. Set `status:` to `planned`, `running` or `done`.
3. Run it: `./run.sh up && ./run.sh bench && ./run.sh down`.
4. Render locally and commit the topic **including `_freeze/`** (see below).

No shared config needs editing: the sidebar and the home page list every
`topics/*/index.qmd` automatically.

## Render and publish

```bash
python -m venv .venv && .venv/Scripts/pip install -r requirements.txt   # once (Linux/macOS: .venv/bin/pip)
export QUARTO_PYTHON="$PWD/.venv/Scripts/python.exe"                      # Linux/macOS: .venv/bin/python
quarto preview      # local preview
quarto render       # full build into _site/
```

`execute: freeze: auto` re-runs a page's code only when the page changes and
saves the output in `_freeze/`. **After a new benchmark run, re-render that
page** (`quarto render topics/<name>/index.qmd`) and commit both
`results/` and `_freeze/`, because CI uses the saved output.

On every push to `main`, `.github/workflows/publish.yml` renders the site and
publishes it to the `gh-pages` branch. Redis is never started in CI.

## Rules

- **Never invent results.** A page shows "Not measured yet" until real CSV files exist.
- Pages read only CSV files from `results/`.
- Cite only real sources, preferably the official Redis docs (`shared/references.bib`).
- **No passwords or secrets in the repo.** Redis runs only on a private Docker
  network with no published ports, so no password is used. If a topic ever
  needs a secret, put it in an ignored file such as `topic.secret.env`.
