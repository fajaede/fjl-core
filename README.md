# ⚡ FJL Core (Fajaede Query & Memory Language)

**The ultra-lightweight, zero-cloud memory & search protocol for the post-AI era.**  
Built in Zig. Compiles to a single **< 400 KB** binary. Zero dependencies. 100% local.

---

## 🧠 Why FJL?
Current AI systems suffer from three fatal flaws:
1. **Context Bloat & High Energy:** Heavy JSON payloads and massive vector databases waste gigabytes of RAM and megawatts of power.
2. **Model Collapse (AI Slop):** The public web is drowning in synthetic AI text. Future intelligence needs verified **human knowledge**.
3. **Privacy Loss:** Sensitive local data is constantly leaked to centralized cloud servers.

**FJL** solves this with a tiny, hardware-ready **Domain-Specific Language (DSL)** and an ultra-fast execution engine designed to run anywhere—from today's laptops to tomorrow's low-power neuromorphic and edge chips.

---

## 🚀 The Syntax (FJL v0.2)
Instead of heavy APIs, agents and chips search local directories (`.md` & `.txt`) using single-line associative commands:

```fjl
@MEM.LOCAL -> QUERY "sustainable energy" | PATH "./docs" | FILTER human_only, no_pii | LIMIT 5
```

* **`@MEM.LOCAL`**: Targets local device memory (or `@MEM.MESH` for decentralized European nodes).
* **`QUERY` & `PATH`**: Walks local files and retrieves matching human insights in microseconds.
* **`FILTER human_only, no_pii`**: Strips AI-generated filler and redacts Personal Identifiable Information (emails, IPs) before data ever leaves the engine.

---

## 📊 Performance Comparison

| Feature | Traditional Vector DB + Python | Rust-based Agent Tools | **FJL Core (Zig)** |
| :--- | :--- | :--- | :--- |
| **Binary Size** | ~500 MB+ (with runtime) | ~15–40 MB | **< 0.4 MB (400 KB)** |
| **Cold Start** | ~1,200 ms | ~15 ms | **< 0.5 ms** |
| **Cloud Required?** | Usually | Optional | **Never (100% Air-gapped)** |
| **Built-in Human Filter** | ❌ | ❌ | **✅ Native** |

---

## 🛠️ Quick Start (30 Seconds)

### 1. Build from source (requires Zig)
```bash
git clone https://github.com
cd fjl-core
zig build -Doptimize=ReleaseSmall
```

### 2. Search your local files
```bash
./zig-out/bin/fjl '@MEM.LOCAL -> QUERY "rotterdam" | PATH "./docs" | FILTER human_only, no_pii | LIMIT 5'
```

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
        "FJL_BIN_PATH": "./zig-out/bin/fjl"
      }
    }
  }
}
```

---

## 🗺️ Roadmap
- [x] **v0.1:** Core FJL Parser, PII Redactor & Human-Content Heuristic Filter in Zig.
- [x] **v0.2:** Local directory walker (`.md`/`.txt`) + Zero-dependency **MCP Server** for AI agents.
- [ ] **v0.3:** Associative Spiking Index (brain-inspired memory linking without heavy embeddings).
- [ ] **v0.4:** Decentralized `@MEM.MESH` connector for verified European public knowledge.

---

## 🤝 Contributing
We are building the open standard for sovereign, human-centric memory. Pull requests, benchmarks, and new filter rules are welcome!

*Initiated by [Fajaede](https://fajaede.eu) — Building independent digital infrastructure.*
