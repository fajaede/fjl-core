import json
import os
from pathlib import Path
import subprocess
import sys


PROJECT_ROOT = Path(__file__).resolve().parents[1]
DEFAULT_BINARY = PROJECT_ROOT / "zig-out" / "bin" / ("fjl.exe" if os.name == "nt" else "fjl")
FJL_BIN = os.environ.get("FJL_BIN_PATH") or str(DEFAULT_BINARY)
DEFAULT_DOCS = os.environ.get("FJL_DEFAULT_DOCS", "")
PROTOCOL_VERSION = "2024-11-05"
TOOL_NAME = "query_fjl_memory"


def inject_default_path(command: str) -> str:
    if not DEFAULT_DOCS:
        return command

    target, separator, pipeline = command.partition("->")
    if not separator or target.strip() not in {"@MEM.LOCAL", "@MEM.AUTO"}:
        return command

    segments = pipeline.split("|")
    if any(segment.strip().startswith("PATH ") for segment in segments):
        return command

    segments.insert(1, f' PATH "{DEFAULT_DOCS}" ')
    return f"{target}{separator}" + "|".join(segments)


def run_fjl_query(command: str) -> tuple[str, bool]:
    command = inject_default_path(command)
    try:
        result = subprocess.run(
            [FJL_BIN, command],
            capture_output=True,
            text=True,
            encoding="utf-8",
            errors="replace",
            timeout=5,
            cwd=PROJECT_ROOT,
            shell=False,
            check=False,
        )
    except FileNotFoundError:
        return (
            f"FJL binary not found at {FJL_BIN}. "
            "Run 'zig build -Doptimize=ReleaseSmall' first or set FJL_BIN_PATH.",
            True,
        )
    except subprocess.TimeoutExpired:
        return "FJL query exceeded the 5-second timeout.", True
    except OSError as error:
        return f"Could not run FJL binary at {FJL_BIN}: {error}", True

    output = "\n".join(
        part.strip() for part in (result.stdout, result.stderr) if part.strip()
    )
    if result.returncode != 0:
        return output or f"FJL exited with status {result.returncode}.", True
    if not output:
        return "FJL completed without producing output.", True
    return output, False


def _error_response(request_id: object, code: int, message: str) -> dict[str, object]:
    return {
        "jsonrpc": "2.0",
        "id": request_id,
        "error": {"code": code, "message": message},
    }


def handle_request(request: object) -> dict[str, object] | None:
    if not isinstance(request, dict):
        return _error_response(None, -32600, "Invalid Request")

    request_id = request.get("id")
    method = request.get("method")
    if request.get("jsonrpc") != "2.0" or not isinstance(method, str):
        return _error_response(request_id, -32600, "Invalid Request")

    if method.startswith("notifications/") and "id" not in request:
        return None
    if "id" not in request:
        return None
    if not isinstance(request_id, (str, int)) or isinstance(request_id, bool):
        return _error_response(None, -32600, "Invalid Request ID")

    if method == "initialize":
        return {
            "jsonrpc": "2.0",
            "id": request_id,
            "result": {
                "protocolVersion": PROTOCOL_VERSION,
                "capabilities": {"tools": {}},
                "serverInfo": {"name": "fjl-core-mcp", "version": "0.4.1"},
            },
        }

    if method == "ping":
        return {"jsonrpc": "2.0", "id": request_id, "result": {}}

    if method == "tools/list":
        return {
            "jsonrpc": "2.0",
            "id": request_id,
            "result": {
                "tools": [
                    {
                        "name": TOOL_NAME,
                        "description": (
                            "Search local .md and .txt files or the European search API "
                            "using FJL syntax. @MEM.MESH always sends only the query; "
                            "@MEM.AUTO tries local files first and sends only the query "
                            "if there are no local matches. Local files are never uploaded. "
                            "Set FJL_DEFAULT_DOCS to configure the default local folder. "
                            "Example: '@MEM.AUTO -> QUERY \"keyword\" | PATH \"./docs\" | "
                            "FILTER human_only, no_pii | LIMIT 5'."
                        ),
                        "inputSchema": {
                            "type": "object",
                            "properties": {
                                "command": {
                                    "type": "string",
                                    "description": "A valid FJL query string.",
                                }
                            },
                            "required": ["command"],
                        },
                    }
                ]
            },
        }

    if method == "tools/call":
        params = request.get("params")
        if not isinstance(params, dict) or params.get("name") != TOOL_NAME:
            return _error_response(request_id, -32602, "Invalid tool call")

        arguments = params.get("arguments")
        if not isinstance(arguments, dict):
            return _error_response(request_id, -32602, "Tool arguments must be an object")

        command = arguments.get("command")
        if not isinstance(command, str) or not command.strip():
            return _error_response(request_id, -32602, "'command' must be a non-empty string")

        output, is_error = run_fjl_query(command)
        result: dict[str, object] = {
            "content": [{"type": "text", "text": output}],
        }
        if is_error:
            result["isError"] = True
        return {"jsonrpc": "2.0", "id": request_id, "result": result}

    return _error_response(request_id, -32601, "Method not found")


def configure_stdio() -> None:
    for stream in (sys.stdin, sys.stdout, sys.stderr):
        reconfigure = getattr(stream, "reconfigure", None)
        if reconfigure is not None:
            reconfigure(encoding="utf-8", errors="replace")


def main() -> None:
    configure_stdio()

    for line in sys.stdin:
        if not line.strip():
            continue
        try:
            request = json.loads(line)
        except json.JSONDecodeError:
            response = _error_response(None, -32700, "Parse error")
        else:
            response = handle_request(request)

        if response is not None:
            sys.stdout.write(
                json.dumps(response, ensure_ascii=False, separators=(",", ":"))
            )
            sys.stdout.write("\n")
            sys.stdout.flush()


if __name__ == "__main__":
    main()
