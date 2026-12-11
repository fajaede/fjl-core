# ⚡ FJL Core (Fajaede Query & Memory Language)

**The ultra-lightweight, zero-cloud memory & search protocol for the post-AI era.**  
Built in Zig. Compiles to a compact native executable. Zero dependencies. 100% local.

---

## 🧠 Why FJL?
Current AI systems suffer from three fatal flaws:
1. **Context Bloat & High Energy:** Heavy JSON payloads and massive vector databases waste gigabytes of RAM and megawatts of power.
2. **Model Collapse (AI Slop):** The public web is drowning in synthetic AI text. Future intelligence needs verified **human knowledge**.
3. **Privacy Loss:** Sensitive local data is constantly leaked to centralized cloud servers.

**FJL** solves this with a tiny, hardware-ready **Domain-Specific Language (DSL)** and an ultra-fast execution engine designed to run anywhere—from today's laptops to tomorrow's low-power neuromorphic and edge chips.

---

## 🚀 The Syntax (FJL v0.5.0)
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
⚡ FJL Engine v0.5.0 | Target: @MEM.LOCAL | Path: ./docs | Query: 'rotterdam' | Limit: 5 | Mode: spiking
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

## 📊 Performance Comparison

| Feature | Traditional Vector DB + Python | Rust-based Agent Tools | **FJL Core (Zig)** |
| :--- | :--- | :--- | :--- |
| **Binary Size** | ~500 MB+ (with runtime) | ~15–40 MB | **Single native executable; size varies by platform** |
| **Cold Start** | ~1,200 ms | ~15 ms | **< 0.5 ms** |
| **Cloud Required?** | Usually | Optional | **Never (100% Air-gapped)** |
| **Built-in Human Filter** | ❌ | ❌ | **✅ Native** |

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

Download the latest published binaries from [GitHub Releases](https://github.com/fajaede/fjl-core/releases/latest). The current release is [v0.5.0](https://github.com/fajaede/fjl-core/releases/tag/v0.5.0). For each `v*` tag, the release workflow builds:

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
- [x] **v0.1:** Core FJL Parser, PII Redactor & Human-Content Heuristic Filter in Zig.
- [x] **v0.2:** Local directory walker (`.md`/`.txt`) + Zero-dependency **MCP Server** for AI agents.
- [x] **v0.3:** Local Hebbian co-occurrence index for associative search without embeddings.
- [x] **v0.4:** `@MEM.MESH` and `@MEM.AUTO` routing to the European search API. The server endpoint must be deployed separately.
- [x] **v0.5:** Persistent binary cache (`fjl.cache`) with automatic invalidation and `REBUILD` ([release notes](https://github.com/fajaede/fjl-core/releases/tag/v0.5.0)).

---

## 🤝 Contributing
We are building the open standard for sovereign, human-centric memory. Pull requests, benchmarks, and new filter rules are welcome!

*Initiated by [Fajaede](https://fajaede.eu) — Building independent digital infrastructure.*
