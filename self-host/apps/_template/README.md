# <project-name>

## Purpose

One paragraph: what this app is for and who uses it.

## Quick Start

```bash
cd self-host/apps/<project-slug>
docker compose up --build -d
```

*   **Frontend:** http://localhost:<port>
*   **Backend API:** http://localhost:<port>

## Tech Stack

* **Backend:**
* **Frontend:**
* **Data stores / infra:**

## Deploy

Where it is reachable (public through the tunnel, or tailnet only), which workflows build and deploy it, and which secrets it reads from Infisical.

## Related Decisions

Decisions specific to this app go in `adrs/` (numbered like `self-host/apps/portfolio/adrs/`). See [`ARCHITECTURE.md`](./ARCHITECTURE.md) for the current design.

See also:

- [`docs/development/monorepo.md`](../../../docs/development/monorepo.md): repo structure and boundaries
- [`CONTRIBUTING.md`](../../../CONTRIBUTING.md): PR and review expectations
