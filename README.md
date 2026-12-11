# ⚡ FJL Core (Fajaede Query & Memory Language)

**The ultra-lightweight, zero-cloud memory & search protocol for the post-AI era.**  
Built in Zig. Compiles to a compact native executable. Zero dependencies. 100% local.

🇳🇱 [Nederlandse uitleg: wanneer gebruik je FJL en hoe werkt het?](README.nl.md)

---

## 🧠 Why FJL?

Current AI systems suffer from three fatal flaws:

1. **Context Bloat & High Energy:** Heavy JSON payloads and massive vector databases waste gigabytes of RAM and megawatts of power.
2. **Model Collapse (AI Slop):** The public web is drowning in synthetic AI text. Future intelligence needs verified **human knowledge**.
3. **Privacy Loss:** Sensitive local data is constantly leaked to centralized cloud servers.

**FJL** solves this with a tiny, hardware-ready **Domain-Specific Language (DSL)** and an ultra-fast execution engine designed to run anywhere—from today's laptops to tomorrow's low-power neuromorphic and edge chips.

---

## 🚀 The Syntax (FJL v0.5.1)

Instead of heavy APIs, agents and chips search local directories (`.md` & `.txt`) using single-line associative commands:

```fjl
@MEM.AUTO -> QUERY "sustainable energy" | PATH "./docs" | FILTER human_only, no_pii | MODE spiking | LIMIT 5
```

* **`@MEM.LOCAL`**: Targets the local device's files; `@MEM.MESH` queries the configured European search API.
* **`QUERY` & `PATH`**: Walks local files and retrieves matching human insights in microseconds.
* **`FILTER human_only, no_pii`**: Heuristically filters common AI clichés and low-diversity text, and redacts common email, IPv4, API-key, and phone-number patterns.
* **`MODE spiking`**: Builds a temporary local Hebbian co-occurrence index and ranks direct and repeated associations; use `MODE exact` to disable associations. Spiking mode is the default.
* **`@MEM.MESH`**: Sends the query to `https://api.fajaede.eu/api/fjl`. **`@MEM.AUTO`** searches locally first and sends only the query to that endpoint if no local lines match. Local files are never uploaded; `human_only` and `no_pii` are rechecked locally on remote results.
* **`FJL_MESH_URL`**: Overrides the MESH endpoint when set; otherwise the API URL above is used.
* **`REBUILD`**: Ignores the local cache and rebuilds it from disk (see below).

### 💾 Local cache (`fjl.cache`)

After the first local search, FJL writes a compact binary snapshot (`fjl.cache`) of the already filtered lines into the search folder. Later searches load that snapshot instead of re-reading and re-filtering every file.

* The cache is rebuilt automatically when a `.md`/`.txt` file is added, removed or changed (path, size or modification time), or when the `FILTER` settings differ from the ones it was built with. A cache built without `no_pii` is never used for a `no_pii` query.
* Add `| REBUILD` to force a rebuild, or delete `fjl.cache`.
* With `no_pii`, lines are redacted **before** they are cached, so the file holds no detected PII. Without filters the cache contains your lines verbatim: treat it like the notes themselves, and keep it out of version control (`fjl.cache` is in `.gitignore`).
* If the folder is read-only, FJL searches from disk and prints a warning.
* `@MEM.MESH` never reads or writes the cache: only local files are cached. `@MEM.AUTO` uses the cache for its local step.

Example with the sample notes in `./docs` (first run builds the cache, the second one reuses it):

```text
$ fjl '@MEM.LOCAL -> QUERY "rotterdam" | PATH "./docs" | FILTER human_only, no_pii | LIMIT 5'
⚡ FJL Engine v0.5.1 | Target: @MEM.LOCAL | Path: ./docs | Query: 'rotterdam' | Limit: 5 | Mode: spiking
🛡️  Filters actief -> Human-Only: true | Zero-PII: true

💾 Cache: HIT (3 regels uit fjl.cache)
  ⚡ [Score: 100] [notes.md:3] Rotterdam is a port city in the Netherlands.
  ⚡ [Score: 100] [notes.md:5] This Rotterdam note includes a synthetic contact address: [REDACTED_EMAIL].
```

Behaviour verified for v0.5.0 (through the MCP server, on `./docs`):

| Scenario | Cache | Result |
| :--- | :--- | :--- |
| `@MEM.LOCAL`, same filters as last run | HIT | Local matches, PII redacted |
| `@MEM.LOCAL`, no local match | HIT | No matches; nothing is sent to the mesh |
| Different `FILTER` settings than the cache | Rebuilt | Filtered and unfiltered caches are never mixed |
| `\| REBUILD` | Rebuilt | Cache ignored even when still valid |
| Note added or removed | Rebuilt | New lines found / removed lines gone |
| `@MEM.AUTO`, no local match | HIT | Only the query is sent to `@MEM.MESH` |
| `@MEM.MESH` | Not used | Remote results, filters rechecked locally |

These are local heuristics, not a guarantee that every AI-generated passage or all sensitive data will be detected.

---

## 🎯 When to use FJL

**Good fit:**

* Your agent should answer from a folder of `.md`/`.txt` notes: project docs, meeting notes, a personal knowledge base.
* The notes contain sensitive data and you want it redacted (`no_pii`) before the agent sees it.
* You want one small local binary instead of a vector database, a Python stack or a cloud service.
* You want a web fallback that sends only the query (`@MEM.AUTO`).

**Not a good fit:**

* Semantic search: FJL matches words and word associations, not meaning. A search for "car" won't find a line that only says "vehicle". Use embeddings for that.
* Other formats: PDF, Word or databases are not read.
* Very large archives: the cache holds all filtered lines in one file; thousands of notes are fine, millions are not what it is built for.

### How a query runs

1. **Parse** the command: target, query, folder, filters and limit.
2. **Load** the filtered lines from `fjl.cache` if it still matches the files and filters; otherwise read the files, apply `human_only`/`no_pii`, and write a new cache.
3. **Associate** (spiking mode): count which words repeatedly appear together, so related words boost a line's score.
4. **Score** each line: +100 if it contains the query, +40 per activated related word. Return the top `LIMIT` lines with file and line number.
5. **Fall back** (`@MEM.AUTO` only): if nothing matched locally, send only the query to `@MEM.MESH` and filter those results locally too.

---

## 📊 Performance (measured, reproducible)

Run the benchmark on your own machine:

```bash
zig build bench -Doptimize=ReleaseFast
```

It measures the real FJL code (parser, filters, `fjl.cache`, spiking index) on 1,000 generated lines in 20 Markdown files, in a temporary folder under `.zig-cache/` that is removed afterwards.

Result on an AMD Ryzen 7 5700G, Windows 11, Zig 0.17.1, ReleaseFast (median of 9 samples):

| Workload | Median | Throughput |
| :--- | ---: | ---: |
| Parse FJL command | 306 ns | 3.3 M cmd/s |
| Filter 1,000 lines (`human_only` + `no_pii`) | 1.30 ms | 56 MB/s |
| Load corpus: rebuild from 20 files | 5.53 ms | — |
| Load corpus: `fjl.cache` hit | 1.56 ms | — |
| Spiking index (909 lines) + activation | 1.08 ms | — |
| Full local query (cache hit, top 5) | 2.65 ms | — |

Numbers depend on your machine. The OS file cache is warm after the first run, so "rebuild" is not cold-disk latency, and process start-up time is not included.

| Feature | **FJL Core (Zig)** |
| :--- | :--- |
| **Binary size** | Under 650 KB on Linux/macOS, under 1 MB on Windows |
| **Dependencies** | None (single native executable) |
| **Cloud required?** | No: `@MEM.LOCAL` works fully offline; `@MEM.MESH`/`@MEM.AUTO` only send the query |
| **Built-in human & PII filter** | ✅ Native |

---

## 🛠️ Quick Start (30 Seconds)

### 1. Build from source (requires Zig)

```bash
git clone https://github.com/fajaede/fjl-core.git
cd fjl-core
zig build -Doptimize=ReleaseSmall
```

### 2. Search your local files

```bash
./zig-out/bin/fjl '@MEM.LOCAL -> QUERY "rotterdam" | PATH "./docs" | FILTER human_only, no_pii | LIMIT 5'
```

## 📦 Pre-built Binaries (No Zig required)

Download the latest published binaries from [GitHub Releases](https://github.com/fajaede/fjl-core/releases/latest). The current release is [v0.5.1](https://github.com/fajaede/fjl-core/releases/tag/v0.5.1). For each `v*` tag, the release workflow builds:

* **Windows:** `fjl-windows-x86_64.exe`
* **macOS (Apple Silicon):** `fjl-macos-apple-silicon`
* **macOS (Intel):** `fjl-macos-x86_64`
* **Linux (x86_64):** `fjl-linux-x86_64`
* **Linux (ARM64):** `fjl-linux-arm64`

The assets are available after all platform builds succeed. Binary size varies by platform.

---

## 🔌 Plug & Play with AI Agents (MCP Server)

Connect `fjl-core` directly to **Claude Desktop**, **Cursor**, or any MCP-compatible agent with zero external Python dependencies. Add this to your MCP configuration:

```json
{
  "mcpServers": {
    "fjl-memory": {
      "command": "python3",
      "args": ["mcp/fjl_mcp.py"],
      "env": {
        "FJL_BIN_PATH": "./zig-out/bin/fjl",
        "FJL_DEFAULT_DOCS": "./docs"
      }
    }
  }
}
```

---

## 🗺️ Roadmap

* [x] **v0.1:** Core FJL Parser, PII Redactor & Human-Content Heuristic Filter in Zig.
* [x] **v0.2:** Local directory walker (`.md`/`.txt`) + Zero-dependency **MCP Server** for AI agents.
* [x] **v0.3:** Local Hebbian co-occurrence index for associative search without embeddings.
* [x] **v0.4:** `@MEM.MESH` and `@MEM.AUTO` routing to the European search API. The server endpoint must be deployed separately.
* [x] **v0.5:** Persistent binary cache (`fjl.cache`) with automatic invalidation and `REBUILD` ([release notes](https://github.com/fajaede/fjl-core/releases/tag/v0.5.0)).
* [x] **v0.5.1:** Reproducible benchmark suite (`zig build bench`) measuring the real FJL code ([release notes](https://github.com/fajaede/fjl-core/releases/tag/v0.5.1)).

---

## 🤝 Contributing

We are building the open standard for sovereign, human-centric memory. Pull requests, benchmarks, and new filter rules are welcome!

*Initiated by [Fajaede](https://fajaede.eu) — Building independent digital infrastructure.*
